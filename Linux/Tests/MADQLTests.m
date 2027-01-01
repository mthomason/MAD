//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLTests.m
//  Linux/Tests
//
//  Ported from MAD/MADTests/MADQLTests.m: the MADQL candidate-2 tokenizer,
//  parser, canonical printer, binder, catalog checks, plan shape and standalone
//  executor.  The executor tests use real SQLite files under per-test temp
//  directories; nothing here needs a server.
//

#import "MADTestSupport.h"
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
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>

#if !__has_feature(objc_arc)
#define MADQL_TEST_RELEASE(object) do { [(object) release]; (object) = nil; } while (0)
#else
#define MADQL_TEST_RELEASE(object) do { (object) = nil; } while (0)
#endif

#pragma mark - Test doubles
@interface MADQLExecutor (MADQLTestsFaultInjection)
- (void)setTestingSuppressLocalInterrupt:(BOOL)suppress;
- (void)setTestingLocalSQLWillStepBlock:(void (^)(void))block;
- (void)testingArmTimeoutWithDuration:(NSTimeInterval)duration;
- (unsigned long long)testingPeakWorkspaceBytes;
@end


static NSUInteger MADQLTestExecuteSQLCalls = 0;
static NSUInteger MADQLTestRefuseAfterExecuteSQLCalls = 0;
static BOOL MADQLTestRefuseExecuteSQL = NO;
static BOOL MADQLTestEchoSQLOnError = NO;
static NSString * const MADQLTestCountingDriverErrorDomain = @"MADQLTestsCountingDriver";

static void MADQLTestProbeFunction(sqlite3_context *context, int argc, sqlite3_value **argv);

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

- (void)dealloc {
	[_condition release];
	[super dealloc];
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
@property (nonatomic, strong) NSDictionary<NSString *, NSURL *> *urls;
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
		_callsBySource = [[NSMutableDictionary alloc] init];
	}
	return self;
}

- (NSUInteger)connectionCallsForSource:(NSString *)name {
	return [[self.callsBySource objectForKey: name] unsignedIntegerValue];
}

- (MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source
										 error:(NSError * __autoreleasing *)error {
	self.connectionCalls += 1;
	NSNumber *previous = [self.callsBySource objectForKey: source.logicalName];
	if (previous == nil) previous = @0;
	[self.callsBySource setObject: @(previous.unsignedIntegerValue + 1) forKey: source.logicalName];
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
	NSURL *url = [self.urls objectForKey: source.logicalName];
	if (url == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADQLTests" code: 1 userInfo: @{
			NSLocalizedDescriptionKey: @"No test URL for this source." }];
		return nil;
	}
	// The engine is ARC and treats this +0, as the Xcode test's ARC return is.
	if (self.countingConnections) return [[[MADQLTestCountingConnection alloc] initWithUrl: url] autorelease];
	return [[[MADDatabaseConnectionSqlite3 alloc] initWithUrl: url] autorelease];
}

- (MADCredential *)credentialForSource:(__unused MADQLSourceDescriptor *)source
								 error:(__unused NSError * __autoreleasing *)error {
	return nil;
}

@end

@interface MADQLTestCatalog : NSObject <MADQLSourceCatalog>
@property (nonatomic, strong) NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tables;
@end

@implementation MADQLTestCatalog
- (NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name
											  error:(NSError * __autoreleasing *)error {
	NSArray<MADQLTableInfo *> *tables = [self.tables objectForKey: name];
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
	MAD_PASS(sqlite3_open(path.UTF8String, &database) == SQLITE_OK, "the fixture database opens");
	for (NSString *statement in statements) {
		char *message = NULL;
		int result = sqlite3_exec(database, statement.UTF8String, NULL, NULL, &message);
		if (result != SQLITE_OK) {
			fprintf(stderr, "SQLite fixture error: %s\n", message ?: "unknown");
		}
		MAD_PASS(result == SQLITE_OK, "the fixture statement runs");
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
		[bindings setObject: MADQLSQLiteSource(name, [urls objectForKey: name]) forKey: name];
	}
	return bindings;
}

static NSDictionary<NSString *, MADQLSourceDescriptor *> *MADQLDummyBindings(void) {
	NSDictionary *bindings = @{
		@"alpha": MADQLSQLiteSource(@"alpha", [NSURL fileURLWithPath: @"/tmp/madql-alpha.sqlite3"]),
		@"beta": MADQLSQLiteSource(@"beta", [NSURL fileURLWithPath: @"/tmp/madql-beta.sqlite3"]),
	};
	return bindings;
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
/// observing NSFileManager directory creation and the shared private-storage
/// directory boundary (which creates owner-private directories without a
/// public-mode Foundation window).  The production executor is not modified
/// for tests: the hook only remembers the exact paths created on the current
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
static IMP MADQLTestPreparePrivateDirectoryOriginalIMP = NULL;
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

static BOOL MADQLTestPreparePrivateDirectoryObservation(id self, SEL _cmd, NSURL *url,
													   BOOL createIfMissing,
													   NSError **error) {
	BOOL result = ((BOOL (*)(id, SEL, NSURL *, BOOL, NSError **))MADQLTestPreparePrivateDirectoryOriginalIMP)(
		self, _cmd, url, createIfMissing, error);
	NSString *path = url.path;
	if (result && createIfMissing && path.length > 0 &&
		[[path lastPathComponent] hasPrefix: @"mad-run-"]) {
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
	Method privateMethod = class_getClassMethod([MADPrivateStorage class],
												@selector(prepareManagedDirectoryAtURL:createIfMissing:error:));
	if (privateMethod != NULL) {
		MADQLTestPreparePrivateDirectoryOriginalIMP = method_setImplementation(
			privateMethod, (IMP)MADQLTestPreparePrivateDirectoryObservation);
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

static void MADQLExpectObjectsEqual(id actual, id expected, const char *label) {
	BOOL same = (actual == expected) || [actual isEqual: expected];
	MAD_PASS(same, "%s: got %s, expected %s", label,
			 [[actual description] UTF8String] ?: "(nil)",
			 [[expected description] UTF8String] ?: "(nil)");
}

static BOOL MADQLHasDiagnostic(NSArray<MADQLDiagnostic *> *diagnostics,
							   NSArray<NSString *> *codes,
							   NSString *reason) {
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		if (![codes containsObject: diagnostic.code]) continue;
		if (reason == nil || [diagnostic.reason isEqualToString: reason]) return YES;
	}
	return NO;
}

static void MADQLExpectDiagnostic(NSArray<MADQLDiagnostic *> *diagnostics,
								  NSArray<NSString *> *codes,
								  NSString *reason,
								  const char *label) {
	BOOL found = MADQLHasDiagnostic(diagnostics, codes, reason);
	MAD_PASS(found, "%s: expected %s in %s", label,
			 [[codes componentsJoinedByString: @","] UTF8String] ?: "",
			 [[diagnostics description] UTF8String] ?: "(none)");
}

static MADQLStatement *MADQLParseExpectSuccess(NSString *text) {
	MADQLStatementParseResult *result = MADQLParseStatement(text);
	MAD_PASS(result.succeeded, "the statement parses: %s",
			 [[result.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MAD_PASS(result.statement != nil, "the parse returns a statement");
	MAD_PASS(result.diagnostics.count == 0, "the parse has no diagnostics: %s",
			 [[result.diagnostics description] UTF8String] ?: "(no diagnostics)");
	return result.statement;
}

static MADQLBoundStatement *MADQLBindExpectSuccess(NSString *text,
													NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings,
													id<MADQLSourceCatalog> catalog) {
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	if (statement == nil) return nil;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: catalog];
	MAD_PASS(bound != nil, "the binder returns a result");
	MAD_PASS(bound.succeeded, "the statement binds: %s",
			 [[bound.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MAD_PASS(bound.diagnostics.count == 0, "the binding has no diagnostics");
	return bound;
}

static MADQLBoundStatement *MADQLBindExpectFailure(NSString *text,
												   NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings,
												   id<MADQLSourceCatalog> catalog) {
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	if (statement == nil) return nil;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: catalog];
	MAD_PASS(bound != nil, "the binder returns a result");
	MAD_PASS(!bound.succeeded, "the statement fails binding");
	MAD_PASS(bound.diagnostics.count > 0, "the binding failure reports diagnostics");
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

static BOOL MADQLArrayContainsToken(NSArray<NSString *> *array, NSString *token) {
	NSString *needle = [token lowercaseString];
	for (NSString *item in array) {
		if (![item isKindOfClass: [NSString class]]) continue;
		if ([[item lowercaseString] rangeOfString: needle].location != NSNotFound) return YES;
	}
	return NO;
}

static BOOL MADQLWarningsMentionFanout(NSArray<NSString *> *warnings) {
	for (NSString *warning in warnings) {
		NSString *lower = [warning lowercaseString];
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
	return [[[NSString alloc] initWithData: slice encoding: NSUTF8StringEncoding] autorelease];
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
	NSArray *rows = @[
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
	];
	return MADQLSortedStrings(rows);
}

static MADQueryResult *MADQLExecuteProgramText(NSString *text,
											   NSDictionary<NSString *, NSURL *> *urls,
											   MADQLTestProvider *provider,
											   MADQLExecutionOptions *options,
											   NSError * __autoreleasing *error) {
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	if (statement == nil) return nil;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MAD_PASS(bound.succeeded, "the statement binds: %s",
			 [[bound.diagnostics description] UTF8String] ?: "(no diagnostics)");
	if (!bound.succeeded) return nil;
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
															 bindings: bindings
															 provider: provider
															  options: options];
	return [executor executeWithError: error];
}

#pragma mark - Parser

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


static void testBug070CancellationOptionsSynchronization(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL070RunOptionsSynchronizationChecks()];
	MAD_PASS(failures.count == 0, "BUG-070 options synchronization failures: %s",
			 [[failures description] UTF8String] ?: "(none)");
}

static void testBug070ConcurrentCancellationIsolation(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL070RunConcurrentIsolationChecks()];
	MAD_PASS(failures.count == 0, "BUG-070 concurrent cancellation isolation failures: %s",
			 [[failures description] UTF8String] ?: "(none)");
}

static void testBug072ProbeCancellerSynchronizedCompletion(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL070RunProbeCompletionChecks()];
	MAD_PASS(failures.count == 0, "BUG-072 probe canceller synchronization failures: %s",
			 [[failures description] UTF8String] ?: "(none)");
}

static void testBug069SequentialHeterogeneousReuseAndImmutability(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL069RunSequentialChecks()];
	[failures addObjectsFromArray: MADQL069RunImmutabilityChecks()];
	MAD_PASS(failures.count == 0, "BUG-069 sequential/immutability failures: %s",
			 [[failures description] UTF8String] ?: "(none)");
}

static void testBug069CompoundAndComposedRuntimeResolution(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL069RunCompoundChecks()];
	MAD_PASS(failures.count == 0, "BUG-069 compound/composed failures: %s",
			 [[failures description] UTF8String] ?: "(none)");
}

static void testBug069ConcurrentSharedStatementIsolation(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL069RunConcurrentChecks()];
	MAD_PASS(failures.count == 0, "BUG-069 concurrent shared-statement failures: %s",
			 [[failures description] UTF8String] ?: "(none)");
}

static void testParserAndIdentifierHelpers(void) {
	MADQLStatement *explicit = MADQLParseExpectSuccess(MADQLExplicitProgram());
	MAD_PASS(explicit != nil, "the explicit program returns a statement");
	MAD_PASS(explicit.rootQuery != nil, "the statement has a root query");
	MAD_PASS(explicit.parameters.count == 0, "the fixture has no parameters");
	MADQLSelectQuery *root = explicit.rootQuery;
	MAD_PASS(root.selectItems.count == 7, "the explicit root projects seven columns");
	MAD_PASS(root.fromRelation.kind == MADQLRelationKindJoin, "the root relation is a join");
	MAD_PASS(root.fromRelation.joinType == MADQLJoinTypeLeft, "the root join is LEFT");
	MAD_PASS(root.fromRelation.left.kind == MADQLRelationKindDerived, "the left input is derived");
	MAD_PASS(root.fromRelation.right.kind == MADQLRelationKindDerived, "the right input is derived");
	MAD_PASS_EQUAL(root.fromRelation.left.alias.text, @"x", "the left derived alias is x");
	MAD_PASS_EQUAL(root.fromRelation.right.alias.text, @"y", "the right derived alias is y");
	MAD_PASS(root.fromRelation.left.query.fromRelation.joinType == MADQLJoinTypeInner,
			 "the alpha child joins inner");
	MAD_PASS(root.fromRelation.right.query.fromRelation.joinType == MADQLJoinTypeLeft,
			 "the beta child joins left");
	MAD_PASS(root.orderByKeys.count == 1, "the root has one order key");
	MAD_PASS(root.orderByKeys[0].direction == MADQLOrderDirectionAscending, "the order is ascending");
	MAD_PASS(!root.orderByKeys[0].nullsWasExplicit, "NULLS placement was not written");

	MADQLStatement *abbreviated = MADQLParseExpectSuccess(MADQLAbbreviatedProgram());
	MAD_PASS(abbreviated.rootQuery.selectItems.count == 7, "the abbreviated root projects seven columns");
	MAD_PASS(abbreviated.rootQuery.fromRelation.joinType == MADQLJoinTypeLeft, "abbreviated LEFT JOIN parses");
	MAD_PASS(abbreviated.rootQuery.orderByKeys.count == 1, "abbreviated ORDER BY parses");
	MAD_PASS(abbreviated.rootQuery.orderByKeys[0].direction == MADQLOrderDirectionAscending,
			 "an omitted direction is ascending");
	MAD_PASS(abbreviated.rootQuery.fromRelation.left.query.fromRelation.joinType == MADQLJoinTypeInner,
			 "an abbreviated JOIN is inner");

	MADQLStatement *plain = MADQLParseExpectSuccess(@"SELECT a.OrderCode FROM alpha.Orders AS a;");
	MAD_PASS(plain.rootQuery.selectItems.count == 1, "the plain select projects one column");
	MADQLSelectItem *item = plain.rootQuery.selectItems[0];
	MAD_PASS(item.kind == MADQLSelectItemKindExpression, "the item is an expression");
	MAD_PASS(item.expression.kind == MADQLExpressionKindReference, "the item is a reference");
	MAD_PASS(item.expression.name.componentCount == 2, "the reference is dotted");
	MAD_PASS_EQUAL(item.expression.name.components[0].text, @"a", "the reference alias is a");
	MAD_PASS_EQUAL(item.expression.name.components[1].text, @"OrderCode", "the reference field is OrderCode");
	MAD_PASS(item.alias == nil, "the plain select has no alias");
	MAD_PASS(plain.rootQuery.fromRelation.kind == MADQLRelationKindTable, "the plain relation is a table");
	MAD_PASS(plain.rootQuery.fromRelation.path.componentCount == 2, "the table path has two components");
	MAD_PASS_EQUAL(plain.rootQuery.fromRelation.path.components[0].text, @"alpha", "the table source is alpha");
	MAD_PASS_EQUAL(plain.rootQuery.fromRelation.path.components[1].text, @"Orders", "the table is Orders");
	MAD_PASS(plain.rootQuery.fromRelation.aliasWasExplicit, "the table alias is explicit");
	MAD_PASS_EQUAL(plain.rootQuery.fromRelation.alias.text, @"a", "the table alias is a");

	MADQLStatement *unaliased = MADQLParseExpectSuccess(@"SELECT alpha.Orders.OrderCode FROM alpha.Orders;");
	MAD_PASS(unaliased.rootQuery.fromRelation.alias == nil, "an unaliased table has no alias token");
	MAD_PASS(!unaliased.rootQuery.fromRelation.aliasWasExplicit, "an unaliased table alias is implicit");
	MAD_PASS(unaliased.rootQuery.selectItems[0].expression.name.componentCount == 3,
			 "a fully qualified reference has three components");

	MAD_PASS(MADQLIsReservedKeyword(@"SELECT"), "SELECT is reserved");
	MAD_PASS(MADQLIsReservedKeyword(@"select"), "reserved words fold ASCII case");
	MAD_PASS(MADQLIsReservedKeyword(@"ORDER"), "ORDER is reserved");
	MAD_PASS(MADQLIsReservedKeyword(@"NULL"), "NULL is reserved");
	MAD_PASS(MADQLIsReservedKeyword(@"DATE"), "DATE is reserved");
	MAD_PASS(!MADQLIsReservedKeyword(@"OrderCode"), "OrderCode is not reserved");
	MAD_PASS(MADQLIsReservedKeyword(@"Order"), "keyword recognition is ASCII case-insensitive");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"OrderCode", NO), @"OrderCode", "a bare identifier stays bare");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"orderCode", NO), @"orderCode", "spelling is preserved");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"select", NO), @"\"select\"", "a keyword is quoted");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"a.b", NO), @"\"a.b\"", "a dotted identifier is quoted");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"OrderCode", YES), @"\"OrderCode\"", "a quoted identifier stays quoted");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"a\"b", YES), @"\"a\"\"b\"", "quotes are doubled");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"1bad", NO), @"\"1bad\"", "a non-bare spelling is quoted");
	MAD_PASS_EQUAL(MADQLCanonicalIdentifier(@"a b", NO), @"\"a b\"", "a spaced identifier is quoted");
	MAD_PASS(MADQLASCIIIdentifierEqual(@"OrderCode", @"ORDERCODE"), "ASCII folding matches identifiers");
	MAD_PASS(MADQLASCIIIdentifierEqual(@"alpha_1", @"ALPHA_1"), "ASCII folding matches underscores and digits");
	MAD_PASS(!MADQLASCIIIdentifierEqual(@"Order", @"Orders"), "different names do not match");
	MAD_PASS(!MADQLASCIIIdentifierEqual(@"Café", @"CAFÉ"), "ASCII folding does not fold non-ASCII letters");
	MAD_PASS(!MADQLASCIIIdentifierEqual(@"ß", @"SS"), "ASCII folding does not expand sharp s");
	MAD_PASS(MADQLASCIIIdentifierEqual(@"日本", @"日本"), "identical Unicode names match");
}

static void testParserGrammarFeatures(void) {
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
		MAD_PASS(result.succeeded, "accepted text parses: %s diagnostics: %s",
				 [text UTF8String], [[result.diagnostics description] UTF8String] ?: "(none)");
		MAD_PASS(result.statement != nil, "accepted text returns a statement");
		MAD_PASS(result.diagnostics.count == 0, "accepted text has no diagnostics");
	}

	MADQLStatement *structured = MADQLParseExpectSuccess(
		@"PARAMETER minimum DECIMAL(12, 2) NULL; "
		@"WITH Detail AS (SELECT d.CustomerId, SUM(d.Amount) AS Total FROM sales.Line AS d GROUP BY d.CustomerId) "
		@"SELECT d.CustomerId, d.Total FROM Detail AS d WHERE d.Total > :minimum ORDER BY d.Total DESC NULLS FIRST;");
	MAD_PASS(structured.parameters.count == 1, "one parameter declaration is parsed");
	MADQLParameterDeclaration *parameter = structured.parameters[0];
	MAD_PASS_EQUAL(parameter.name.text, @"minimum", "the parameter is named min");
	MAD_PASS(!parameter.name.quoted, "the parameter name is bare");
	MAD_PASS(parameter.typeKind == MADQLParameterTypeKindDecimal, "the parameter is DECIMAL");
	MAD_PASS(parameter.precision == 12, "the parameter precision is 12");
	MAD_PASS(parameter.scale == 2, "the parameter scale is 2");
	MAD_PASS(parameter.nullable, "the parameter is nullable");
	MAD_PASS(structured.rootQuery.withDefinitions.count == 1, "one WITH definition is parsed");
	MAD_PASS_EQUAL(structured.rootQuery.withDefinitions[0].name.text, @"Detail", "the WITH name is Detail");
	MAD_PASS(structured.rootQuery.withDefinitions[0].query != nil, "the WITH body is parsed");
	MAD_PASS(structured.rootQuery.orderByKeys.count == 1, "the structured query has one order key");
	MAD_PASS(structured.rootQuery.orderByKeys[0].direction == MADQLOrderDirectionDescending,
			 "the structured order is descending");
	MAD_PASS(structured.rootQuery.orderByKeys[0].nullsPlacement == MADQLNullsPlacementFirst,
			 "the structured order places NULLS FIRST");
	MAD_PASS(structured.rootQuery.orderByKeys[0].nullsWasExplicit, "NULLS FIRST was explicit");
	MAD_PASS(structured.rootQuery.whereExpression.kind == MADQLExpressionKindComparison,
			 "the WHERE is a comparison");
	MAD_PASS(structured.rootQuery.whereExpression.operation == MADQLExpressionOperatorGreaterThan,
			 "the WHERE compares greater-than");
	MAD_PASS(structured.rootQuery.whereExpression.right.kind == MADQLExpressionKindParameter,
			 "the WHERE right operand is a parameter");
	MAD_PASS_EQUAL(structured.rootQuery.whereExpression.right.parameterName, @"minimum",
				   "the WHERE right operand is :minimum");

	MADQLStatement *expressions = MADQLParseExpectSuccess(
		@"SELECT COUNT(DISTINCT a.OrderCode) AS n, COUNT(*) AS row_count, SUM(a.Qty) AS total, "
		@"COALESCE(a.Qty, 0) AS q, CASE WHEN a.Qty > 1 THEN 'many' ELSE 'one' END AS label "
		@"FROM alpha.Lines AS a WHERE a.Item NOT LIKE 'x%' AND a.OrderId BETWEEN 1 AND 3 OR NOT a.Qty IS NULL "
		@"ORDER BY n DESC NULLS FIRST;");
	MADQLSelectQuery *exprRoot = expressions.rootQuery;
	MAD_PASS(exprRoot.selectItems.count == 5, "five expression items are parsed");
	MADQLSelectItem *countDistinct = exprRoot.selectItems[0];
	MAD_PASS(countDistinct.expression.kind == MADQLExpressionKindAggregate, "the first item is an aggregate");
	MAD_PASS(countDistinct.expression.aggregateKind == MADQLAggregateKindCount, "the first item is COUNT");
	MAD_PASS(countDistinct.expression.aggregateDistinct, "COUNT is DISTINCT");
	MAD_PASS(!countDistinct.expression.aggregateStar, "COUNT(DISTINCT ...) is not a star");
	MAD_PASS_EQUAL(countDistinct.alias.text, @"n", "the first alias is n");
	MAD_PASS(countDistinct.aliasWasExplicitAS, "the first alias uses AS");
	MADQLSelectItem *countStar = exprRoot.selectItems[1];
	MAD_PASS(countStar.expression.kind == MADQLExpressionKindAggregate, "the second item is an aggregate");
	MAD_PASS(countStar.expression.aggregateKind == MADQLAggregateKindCount, "the second item is COUNT");
	MAD_PASS(countStar.expression.aggregateStar, "COUNT(*) is a star");
	MAD_PASS(exprRoot.selectItems[2].expression.aggregateKind == MADQLAggregateKindSum, "the third item is SUM");
	MADQLSelectItem *coalesce = exprRoot.selectItems[3];
	MAD_PASS(coalesce.expression.kind == MADQLExpressionKindCoalesce, "the fourth item is COALESCE");
	MAD_PASS(coalesce.expression.arguments.count == 2, "COALESCE has two arguments");
	MADQLSelectItem *caseItem = exprRoot.selectItems[4];
	MAD_PASS(caseItem.expression.kind == MADQLExpressionKindCase, "the fifth item is CASE");
	MAD_PASS(caseItem.expression.elseExpression != nil, "CASE has an ELSE");
	MAD_PASS(caseItem.expression.arguments.count >= 1, "CASE has WHEN/THEN operands");
	MADQLExpression *where = exprRoot.whereExpression;
	MAD_PASS(where.kind == MADQLExpressionKindLogical, "the WHERE root is logical");
	MAD_PASS(where.operation == MADQLExpressionOperatorOr, "the WHERE root is OR");
	MAD_PASS(where.left.kind == MADQLExpressionKindLogical, "the WHERE left is logical");
	MAD_PASS(where.left.operation == MADQLExpressionOperatorAnd, "the WHERE left is AND");
	MAD_PASS(where.left.left.kind == MADQLExpressionKindLike, "the WHERE left-left is LIKE");
	MAD_PASS(where.left.left.operation == MADQLExpressionOperatorNotLike, "the WHERE left-left is NOT LIKE");
	MAD_PASS(where.left.right.kind == MADQLExpressionKindBetween, "the WHERE left-right is BETWEEN");
	MAD_PASS(where.left.right.operation == MADQLExpressionOperatorBetween, "the WHERE left-right is BETWEEN op");
	MAD_PASS(where.right.kind == MADQLExpressionKindNot, "the WHERE right is NOT");
	MAD_PASS(where.right.operand.kind == MADQLExpressionKindIsNull, "the NOT operand is IS NULL");
	MAD_PASS(exprRoot.orderByKeys[0].direction == MADQLOrderDirectionDescending, "ORDER BY is DESC");
	MAD_PASS(exprRoot.orderByKeys[0].nullsPlacement == MADQLNullsPlacementFirst, "ORDER BY is NULLS FIRST");
	MAD_PASS(exprRoot.orderByKeys[0].nullsWasExplicit, "NULLS FIRST was explicit");
}

static void testParserDiagnostics(void) {
	MADQLStatementParseResult *v1 = MADQLParseStatement(@"MADQL 1; SELECT a.OrderCode FROM alpha.Orders AS a;");
	MAD_PASS(!v1.succeeded, "MADQL 1 is rejected");
	MAD_PASS(v1.statement == nil, "a version failure returns no statement");
	MADQLExpectDiagnostic(v1.diagnostics, @[ @"E_VERSION" ], @"unsupported_version", "MADQL 1");

	MADQLStatementParseResult *v2 = MADQLParseStatement(@"MADQL 2; SELECT a.OrderCode FROM alpha.Orders AS a;");
	MAD_PASS(!v2.succeeded, "MADQL 2 is rejected");
	MAD_PASS(v2.statement == nil, "a version failure returns no statement");
	MADQLExpectDiagnostic(v2.diagnostics, @[ @"E_VERSION" ], @"unsupported_version", "MADQL 2");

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
		MAD_PASS(!result.succeeded, "malformed input is rejected: %s", [text UTF8String]);
		MAD_PASS(result.statement == nil, "malformed input returns no statement: %s", [text UTF8String]);
		MAD_PASS(result.diagnostics.count > 0, "malformed input reports a diagnostic");
		MAD_PASS_EQUAL(result.diagnostics.firstObject.code, @"E_SYNTAX", "malformed input is E_SYNTAX");
	}

	MADQLStatementParseResult *limit = MADQLParseStatement(
		@"SELECT a.OrderCode FROM alpha.Orders AS a LIMIT 5;");
	MAD_PASS(!limit.succeeded, "LIMIT is rejected");
	MAD_PASS(limit.statement == nil, "LIMIT returns no statement");
	BOOL limitCode = [limit.diagnostics.firstObject.code isEqualToString: @"E_SYNTAX"] ||
					 [limit.diagnostics.firstObject.code isEqualToString: @"E_UNSUPPORTED"];
	MAD_PASS(limitCode, "LIMIT is E_SYNTAX or E_UNSUPPORTED: %s",
			 [[limit.diagnostics description] UTF8String] ?: "(none)");

	MADQLStatementParseResult *bom = MADQLParseStatement(@"\uFEFFSELECT a.OrderCode FROM alpha.Orders AS a;");
	MAD_PASS(!bom.succeeded, "a BOM is rejected");
	MAD_PASS(bom.statement == nil, "a BOM returns no statement");
	MAD_PASS_EQUAL(bom.diagnostics.firstObject.code, @"E_SYNTAX", "a BOM is E_SYNTAX");

	unichar nulCharacter = 0;
	NSString *nulText = [@"SELECT a.OrderCode FROM alpha.Orders AS a;"
						 stringByAppendingString: [NSString stringWithCharacters: &nulCharacter length: 1]];
	MADQLStatementParseResult *nul = MADQLParseStatement(nulText);
	MAD_PASS(!nul.succeeded, "a NUL byte is rejected");
	MAD_PASS(nul.statement == nil, "a NUL byte returns no statement");
	MAD_PASS_EQUAL(nul.diagnostics.firstObject.code, @"E_SYNTAX", "a NUL byte is E_SYNTAX");
}

static void testParserSpansAndQuotedNames(void) {
	NSString *text = @"SELECT \"日本\".x AS y FROM alpha.Orders AS a WHERE a.OrderCode = 'café';";
	NSArray<MADQLDiagnostic *> *tokenDiagnostics = nil;
	NSArray<MADQLSyntaxToken *> *tokens = MADQLTokenizeStatement(text, &tokenDiagnostics);
	MAD_PASS(tokenDiagnostics == nil || tokenDiagnostics.count == 0, "tokenizing succeeds");
	MAD_PASS(tokens.count > 0, "tokenizing produces tokens");
	MADQLSyntaxToken *multibyteIdentifier = nil;
	MADQLSyntaxToken *multibyteString = nil;
	for (MADQLSyntaxToken *token in tokens) {
		if (token.kind == MADQLSyntaxTokenKindIdentifier && [token.text isEqualToString: @"日本"]) multibyteIdentifier = token;
		if (token.kind == MADQLSyntaxTokenKindString && [token.text isEqualToString: @"café"]) multibyteString = token;
	}
	MAD_PASS(multibyteIdentifier != nil, "the multibyte identifier token is found");
	MAD_PASS(multibyteString != nil, "the multibyte string token is found");
	NSRange identRange = [text rangeOfString: @"\"日本\""];
	MAD_PASS(identRange.location != NSNotFound, "the multibyte identifier text is located");
	NSUInteger identStart = MADQLUTF8Offset(text, identRange.location);
	NSUInteger identEnd = identStart + [@"\"日本\"" lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS(multibyteIdentifier.startByte == identStart, "the identifier span starts at the UTF-8 byte");
	MAD_PASS(multibyteIdentifier.endByte == identEnd, "the identifier span ends at the UTF-8 byte");
	MAD_PASS(multibyteIdentifier.quoted, "the identifier is quoted");
	MAD_PASS(multibyteIdentifier.line == 1, "the identifier is on line 1");
	MAD_PASS(multibyteIdentifier.column == 8, "the identifier starts at Unicode scalar column 8");
	NSRange stringRange = [text rangeOfString: @"'café'"];
	MAD_PASS(stringRange.location != NSNotFound, "the multibyte string text is located");
	NSUInteger stringStart = MADQLUTF8Offset(text, stringRange.location);
	NSUInteger stringEnd = stringStart + [@"'café'" lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS(multibyteString.startByte == stringStart, "the string span starts at the UTF-8 byte");
	MAD_PASS(multibyteString.endByte == stringEnd, "the string span ends at the UTF-8 byte");
	MAD_PASS(multibyteString.quoted, "the string is quoted");
	MAD_PASS(stringStart > stringRange.location, "UTF-8 byte offsets exceed UTF-16 locations after multibyte text");

	MADQLSyntaxToken *first = tokens.firstObject;
	MAD_PASS(first.kind == MADQLSyntaxTokenKindKeyword, "the first token is a keyword");
	MAD_PASS_EQUAL(first.keyword, @"SELECT", "the first keyword is SELECT");
	MAD_PASS(first.startByte == 0 && first.endByte == 6, "the first token spans bytes 0..6");
	MAD_PASS(first.line == 1 && first.column == 1, "the first token starts at line 1 column 1");

	NSString *bad = @"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = 'café日本' AND f(o.OrderCode);";
	MADQLStatementParseResult *parsed = MADQLParseStatement(bad);
	MAD_PASS(!parsed.succeeded, "a function call is rejected");
	MADQLDiagnostic *diagnostic = parsed.diagnostics.firstObject;
	MAD_PASS_EQUAL(diagnostic.code, @"E_SYNTAX", "the function call is E_SYNTAX");
	MAD_PASS(diagnostic.span != nil, "the diagnostic carries a span");
	NSRange fRange = [bad rangeOfString: @"f("];
	MAD_PASS(fRange.location != NSNotFound, "the function token is located");
	NSUInteger fByte = MADQLUTF8Offset(bad, fRange.location);
	NSUInteger parenByte = fByte + 1;
	MAD_PASS(diagnostic.span.startByte == fByte || diagnostic.span.startByte == parenByte,
			 "the diagnostic span starts at the offending token in UTF-8 bytes");
	MAD_PASS(diagnostic.span.endByte > diagnostic.span.startByte, "the diagnostic span is non-empty");
	NSString *slice = MADQLUTF8Slice(bad, diagnostic.span);
	BOOL sliceOkay = [slice isEqualToString: @"f"] || [slice isEqualToString: @"("] ||
					 [slice isEqualToString: @"f("] || [slice isEqualToString: @"f(o.OrderCode)"];
	MAD_PASS(sliceOkay, "the diagnostic span decodes to the offending token: %s",
			 [slice UTF8String] ?: "(nil)");

	MADQLStatement *quoted = MADQLParseExpectSuccess(
		@"SELECT q.\"total.amount\" AS \"select\", q.\"select\" plain -- line comment\n"
		@"FROM alpha.\"Order.Table\" AS q /* block comment */\n"
		@"WHERE q.\"select\" <> 'it''s';");
	MADQLSelectQuery *query = quoted.rootQuery;
	MAD_PASS(query.selectItems.count == 2, "two quoted items parse");
	MADQLSelectItem *firstItem = query.selectItems[0];
	MAD_PASS(firstItem.expression.kind == MADQLExpressionKindReference, "the first item is a reference");
	MAD_PASS(firstItem.expression.name.componentCount == 2, "the first reference is dotted");
	MAD_PASS_EQUAL(firstItem.expression.name.components[0].text, @"q", "the alias is unquoted");
	MAD_PASS(!firstItem.expression.name.components[0].quoted, "the alias is not quoted");
	MAD_PASS_EQUAL(firstItem.expression.name.components[1].text, @"total.amount", "the dotted field is decoded");
	MAD_PASS(firstItem.expression.name.components[1].quoted, "the dotted field is quoted");
	MAD_PASS_EQUAL(firstItem.alias.text, @"select", "the keyword alias is decoded");
	MAD_PASS(firstItem.alias.quoted, "the keyword alias is quoted");
	MAD_PASS(firstItem.aliasWasExplicitAS, "the first alias uses AS");
	MADQLSelectItem *secondItem = query.selectItems[1];
	MAD_PASS_EQUAL(secondItem.expression.name.components[1].text, @"select", "the second field is decoded");
	MAD_PASS(secondItem.expression.name.components[1].quoted, "the second field is quoted");
	MAD_PASS_EQUAL(secondItem.alias.text, @"plain", "the implicit alias is decoded");
	MAD_PASS(!secondItem.alias.quoted, "the implicit alias is unquoted");
	MAD_PASS(!secondItem.aliasWasExplicitAS, "the second alias omits AS");
	MADQLRelation *relation = query.fromRelation;
	MAD_PASS(relation.kind == MADQLRelationKindTable, "the relation is a table");
	MAD_PASS(relation.path.componentCount == 2, "the path has two components");
	MAD_PASS_EQUAL(relation.path.components[0].text, @"alpha", "the source is alpha");
	MAD_PASS_EQUAL(relation.path.components[1].text, @"Order.Table", "the quoted table keeps its dot");
	MAD_PASS(relation.path.components[1].quoted, "the table component is quoted");
	MAD_PASS_EQUAL(relation.alias.text, @"q", "the table alias is q");
	MAD_PASS(relation.aliasWasExplicit, "the table alias is explicit");
	MADQLExpression *where = query.whereExpression;
	MAD_PASS(where.kind == MADQLExpressionKindComparison, "the WHERE is a comparison");
	MAD_PASS(where.operation == MADQLExpressionOperatorNotEqual, "the WHERE is not-equal");
	MAD_PASS_EQUAL(where.left.name.components[1].text, @"select", "the WHERE field is select");
	MAD_PASS(where.left.name.components[1].quoted, "the WHERE field is quoted");
	MAD_PASS(where.right.kind == MADQLExpressionKindLiteral, "the right operand is a literal");
	MAD_PASS(where.right.literalKind == MADQLLiteralKindString, "the literal is a string");
	MAD_PASS_EQUAL(where.right.literalText, @"it's", "a doubled quote is unescaped");

	MADQLStatement *doubled = MADQLParseExpectSuccess(@"SELECT \"a\"\"b\" FROM d.\"t\"\"u\"");
	MAD_PASS_EQUAL(doubled.rootQuery.selectItems[0].expression.name.components[0].text, @"a\"b",
				   "a doubled identifier quote is decoded");
	MAD_PASS(doubled.rootQuery.selectItems[0].expression.name.components[0].quoted,
			 "the doubled identifier is quoted");
	MAD_PASS_EQUAL(doubled.rootQuery.fromRelation.path.components[1].text, @"t\"u",
				   "the doubled table quote is decoded");
	MAD_PASS(doubled.rootQuery.fromRelation.path.components[1].quoted, "the doubled table is quoted");
}

static void testCanonicalPrinter(void) {
	MADQLStatement *explicit = MADQLParseExpectSuccess(MADQLExplicitProgram());
	NSString *canonical = MADQLCanonicalTextForStatement(explicit);
	MAD_PASS(canonical != nil, "canonical text is produced");
	MAD_PASS([canonical rangeOfString: @" AS "].location != NSNotFound, "canonical text spells AS: %s",
			 [canonical UTF8String]);
	MAD_PASS([canonical rangeOfString: @"INNER JOIN"].location != NSNotFound, "canonical text spells INNER JOIN");
	MAD_PASS([canonical rangeOfString: @"LEFT OUTER JOIN"].location != NSNotFound,
			 "canonical text spells LEFT OUTER JOIN");
	MAD_PASS([canonical rangeOfString: @"ORDER BY"].location != NSNotFound, "canonical text spells ORDER BY");
	MAD_PASS([canonical rangeOfString: @" ASC;"].location != NSNotFound, "canonical text spells ASC;");
	MAD_PASS([[canonical stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]] hasSuffix: @";"], "canonical text ends with a semicolon");
	NSUInteger semicolons = 0;
	for (NSUInteger index = 0; index < canonical.length; index++) {
		if ([canonical characterAtIndex: index] == ';') semicolons++;
	}
	MAD_PASS(semicolons == 1, "canonical text has one semicolon: %lu", (unsigned long)semicolons);

	MADQLStatement *reparsed = MADQLParseExpectSuccess(canonical);
	NSString *reprinted = MADQLCanonicalTextForStatement(reparsed);
	MAD_PASS_EQUAL(reprinted, canonical, "reparsing and reprinting canonical text is byte-identical");

	MADQLStatement *abbreviated = MADQLParseExpectSuccess(MADQLAbbreviatedProgram());
	NSString *abbreviatedCanonical = MADQLCanonicalTextForStatement(abbreviated);
	MAD_PASS_EQUAL(abbreviatedCanonical, canonical, "abbreviated input prints the same canonical text");
	MADQLBoundStatement *bound = MADQLBindExpectSuccess(MADQLExplicitProgram(), MADQLDummyBindings(), nil);
	MAD_PASS_EQUAL(MADQLCanonicalTextForBoundStatement(bound), canonical,
				   "the bound canonical text matches the explicit statement");
	MADQLBoundStatement *abbreviatedBound = MADQLBindExpectSuccess(MADQLAbbreviatedProgram(), MADQLDummyBindings(), nil);
	MAD_PASS_EQUAL(MADQLCanonicalTextForBoundStatement(abbreviatedBound), canonical,
				   "the abbreviated bound canonical text matches the explicit canonical text");
}

static void testCanonicalUnaliasedSourceQualifiedReferencesBind(void) {
	NSString *text = @"SELECT alpha.Orders.OrderCode FROM alpha.Orders "
		@"ORDER BY alpha.Orders.OrderCode ASC;";
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	NSString *canonical = MADQLCanonicalTextForStatement(statement);
	MAD_PASS(canonical != nil, "canonical text exists");
	MAD_PASS([canonical rangeOfString: @"Orders AS Orders"].location == NSNotFound,
			 "canonical text does not invent an explicit alias for an unaliased table");
	MADQLStatement *reparsed = MADQLParseExpectSuccess(canonical);
	MAD_PASS_EQUAL(MADQLCanonicalTextForStatement(reparsed), canonical,
				   "the canonical text reparses and reprints identically");
	MADQLBoundStatement *bound = MADQLBindExpectSuccess(canonical, MADQLDummyBindings(), nil);
	MAD_PASS_EQUAL(MADQLCanonicalTextForBoundStatement(bound), canonical,
				   "the canonical text binds and preserves its canonical form");
}

#pragma mark - Binder

static void testBinderFixtureOrderAndIdentity(void) {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLStatement *statement = MADQLParseExpectSuccess(MADQLExplicitProgram());
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MAD_PASS(bound.succeeded, "the fixture binds: %s",
			 [[bound.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MAD_PASS(!bound.catalogChecked, "a catalog-less bind is not catalog-checked");
	MAD_PASS(bound.rootNodeID != nil, "the root node ID is set");
	MAD_PASS(bound.nodesByID.count == 3, "the fixture has three bound nodes");
	MAD_PASS(bound.orderedNodes.count == 3, "three nodes are reachable");
	MADQLBoundNode *root = [bound.nodesByID objectForKey: bound.rootNodeID];
	MAD_PASS(root != nil, "the root node exists");
	MAD_PASS(root.isRoot, "the root node is marked root");
	MAD_PASS(root.reachable, "the root node is reachable");
	MAD_PASS_EQUAL(root.name, @"root", "the root node is named root");
	MAD_PASS_EQUAL(bound.orderedNodes.lastObject.nodeID, bound.rootNodeID, "the root is last in order");
	MAD_PASS(root.dependencies.count == 2, "the root has two dependencies");
	MAD_PASS(root.inputs.count == 2, "the root has two inputs");
	MAD_PASS_EQUAL(root.inputs[0].alias, @"x", "the first input alias is x");
	MAD_PASS_EQUAL(root.inputs[1].alias, @"y", "the second input alias is y");
	MAD_PASS(root.inputs[0].isDerived && root.inputs[1].isDerived, "both root inputs are derived");
	MAD_PASS(root.inputs[0].explicitAlias && root.inputs[1].explicitAlias, "both root inputs name aliases");
	MAD_PASS(root.inputs[0].upstreamNodeID != nil && root.inputs[1].upstreamNodeID != nil,
			 "both root inputs have upstream nodes");
	NSSet *rootDeps = [NSSet setWithArray: root.dependencies];
	MADQLExpectObjectsEqual(rootDeps, ([NSSet setWithObjects: root.inputs[0].upstreamNodeID,
										root.inputs[1].upstreamNodeID, nil]),
							"the root dependencies are its two inputs");

	NSMutableSet *childNames = [NSMutableSet set];
	NSMutableSet *childSources = [NSMutableSet set];
	for (NSUInteger index = 0; index < 2; index++) {
		MADQLBoundNode *child = bound.orderedNodes[index];
		MAD_PASS(!child.isRoot, "a child is not root");
		MAD_PASS(child.reachable, "a child is reachable");
		MAD_PASS(child.kind == MADQLBoundNodeKindSourceLocal, "a child is source-local");
		MAD_PASS(child.nodeID.length > 0, "a child has a stable node ID");
		MAD_PASS(child.sourceName != nil, "a child names its source");
		[childNames addObject: child.name];
		[childSources addObject: child.sourceName];
		MAD_PASS(child.dependencies.count == 0, "a source-local child has no upstream dependencies");
		if ([child.name isEqualToString: @"x"]) {
			MAD_PASS(child.outputs.count == 6, "the alpha child projects six columns");
		} else {
			MAD_PASS(child.outputs.count == 3, "the beta child projects three columns");
		}
	}
	MADQLExpectObjectsEqual(childNames, ([NSSet setWithObjects: @"x", @"y", nil]), "child names are x and y");
	MADQLExpectObjectsEqual(childSources, ([NSSet setWithObjects: @"alpha", @"beta", nil]),
							"child sources are alpha and beta");

	MADQLBoundNode *rootNode = bound.orderedNodes.lastObject;
	NSMutableArray<NSString *> *outputKeys = [NSMutableArray array];
	for (MADQLBoundOutput *output in rootNode.outputs) {
		[outputKeys addObject: output.key];
		MAD_PASS(output.identifier != nil, "a root output has an identity");
	}
	MADQLExpectObjectsEqual(outputKeys,
							(@[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ]),
							"the root output keys keep projection order");
	MAD_PASS(rootNode.outputs.count == 7, "the root has seven outputs");
	for (MADQLBoundOutput *output in rootNode.outputs) {
		MAD_PASS(output.expression != nil, "a root output has an expression");
		MAD_PASS(output.key.length > 0, "a root output key is nonempty");
	}
	NSUInteger totalOutputs = 0;
	NSMutableSet *identifiers = [NSMutableSet set];
	for (MADQLBoundNode *node in bound.orderedNodes) {
		NSArray<MADQueryColumn *> *columns = [bound.columnsByNodeID objectForKey: node.nodeID];
		MAD_PASS(columns != nil, "every node has result columns");
		NSMutableArray<NSString *> *columnKeys = [NSMutableArray array];
		for (MADQueryColumn *column in columns) [columnKeys addObject: column.key];
		NSMutableArray<NSString *> *nodeKeys = [NSMutableArray array];
		for (MADQLBoundOutput *output in node.outputs) {
			[nodeKeys addObject: output.key];
			totalOutputs++;
			MAD_PASS(output.identifier != nil, "every output has an identity");
			[identifiers addObject: output.identifier];
		}
		MADQLExpectObjectsEqual(columnKeys, nodeKeys, "columns match output keys in order");
	}
	MAD_PASS(identifiers.count == totalOutputs, "output identities are unique across the statement");

	MADQLStatement *statementAgain = MADQLParseExpectSuccess(MADQLExplicitProgram());
	MADQLBoundStatement *boundAgain = [MADQLBinder bindStatement: statementAgain bindings: bindings catalog: nil];
	MAD_PASS(boundAgain.succeeded, "the second bind succeeds");
	NSMutableArray<NSString *> *ids = [NSMutableArray array];
	NSMutableArray<NSString *> *idsAgain = [NSMutableArray array];
	for (NSUInteger index = 0; index < bound.orderedNodes.count; index++) {
		[ids addObject: bound.orderedNodes[index].nodeID];
		[idsAgain addObject: boundAgain.orderedNodes[index].nodeID];
	}
	MADQLExpectObjectsEqual(ids, idsAgain, "node IDs are deterministic across binds");
	MADQLBoundNode *rootAgain = boundAgain.orderedNodes.lastObject;
	for (NSUInteger index = 0; index < rootNode.outputs.count; index++) {
		MAD_PASS_EQUAL(rootNode.outputs[index].identifier, rootAgain.outputs[index].identifier,
					   "output identities are deterministic across binds");
		MAD_PASS_EQUAL(rootNode.outputs[index].key, rootAgain.outputs[index].key,
					   "output keys are deterministic across binds");
	}

	MADQLBoundStatement *first = MADQLBindExpectSuccess(
		@"SELECT o.OrderCode AS code, o.AccountId AS acct FROM alpha.Orders AS o ORDER BY acct ASC;",
		bindings, nil);
	MADQLBoundStatement *second = MADQLBindExpectSuccess(
		@"SELECT ord.OrderCode AS code, ord.AccountId AS acct FROM alpha.Orders AS ord ORDER BY acct ASC;",
		bindings, nil);
	MAD_PASS_EQUAL(first.rootNodeID, second.rootNodeID, "an alias rename keeps the root node ID");
	MADQLBoundNode *firstRoot = [first.nodesByID objectForKey: first.rootNodeID];
	MADQLBoundNode *secondRoot = [second.nodesByID objectForKey: second.rootNodeID];
	MAD_PASS(firstRoot.outputs.count == secondRoot.outputs.count, "an alias rename keeps output count");
	NSMutableArray<NSString *> *firstKeys = [NSMutableArray array];
	NSMutableArray<NSString *> *secondKeys = [NSMutableArray array];
	for (NSUInteger index = 0; index < firstRoot.outputs.count; index++) {
		MADQLBoundOutput *left = firstRoot.outputs[index];
		MADQLBoundOutput *right = secondRoot.outputs[index];
		MAD_PASS_EQUAL(left.identifier, right.identifier, "an alias rename keeps output identifiers");
		MAD_PASS_EQUAL(left.key, right.key, "an alias rename keeps public keys");
		[firstKeys addObject: left.key];
		[secondKeys addObject: right.key];
	}
	MADQLExpectObjectsEqual(firstKeys, (@[ @"code", @"acct" ]), "the first output keys are code and acct");
	MADQLExpectObjectsEqual(secondKeys, (@[ @"code", @"acct" ]), "the renamed output keys are code and acct");
}

static void testBinderScopeAndConditions(void) {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *siblings = MADQLBindExpectSuccess(
		@"SELECT s.OrderCode, s.AccountId, w.Email "
		@"FROM (SELECT r.OrderCode, r.AccountId FROM alpha.Orders AS r) AS s "
		@"LEFT OUTER JOIN (SELECT r.AccountId, r.Email FROM beta.Accounts AS r) AS w "
		@"    ON s.AccountId = w.AccountId ORDER BY s.OrderCode ASC;",
		bindings, nil);
	MAD_PASS(siblings.orderedNodes.count == 3, "sibling alias reuse binds three nodes");
	MAD_PASS(siblings.orderedNodes.lastObject.isRoot, "the sibling query root is last");
	NSMutableSet *childNames = [NSMutableSet set];
	for (NSUInteger index = 0; index < 2; index++) [childNames addObject: siblings.orderedNodes[index].name];
	MADQLExpectObjectsEqual(childNames, ([NSSet setWithObjects: @"s", @"w", nil]),
							"the sibling children are s and w");

	MADQLBoundStatement *duplicateAlias = MADQLBindExpectFailure(
		@"SELECT a.OrderCode FROM alpha.Orders AS a INNER JOIN alpha.Lines AS a ON a.OrderId = a.OrderId;",
		bindings, nil);
	MADQLExpectDiagnostic(duplicateAlias.diagnostics, @[ @"E_DUPLICATE" ], nil, "duplicate alias");

	MADQLBoundStatement *unknownAlias = MADQLBindExpectFailure(
		@"SELECT q.OrderCode FROM alpha.Orders AS a;", bindings, nil);
	MADQLExpectDiagnostic(unknownAlias.diagnostics, @[ @"E_FIELD", @"E_REFERENCE" ], nil, "unknown alias");

	MADQLBoundStatement *ambiguous = MADQLBindExpectFailure(
		@"SELECT OrderId FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId;",
		bindings, nil);
	MADQLExpectDiagnostic(ambiguous.diagnostics, @[ @"E_FIELD" ], @"ambiguous_field", "ambiguous bare field");

	MADQLBoundStatement *hidden = MADQLBindExpectFailure(
		@"SELECT s.OrderCode, w.Email "
		@"FROM (SELECT o.OrderCode FROM alpha.Orders AS o) AS s "
		@"LEFT OUTER JOIN (SELECT a.Email FROM beta.Accounts AS a) AS w "
		@"    ON s.AccountId = w.AccountId;",
		bindings, nil);
	MADQLExpectDiagnostic(hidden.diagnostics, @[ @"E_FIELD" ], @"not_projected", "hidden join key");

	MADQLBoundStatement *unknownChildOutput = MADQLBindExpectFailure(
		@"SELECT s.Missing FROM (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) AS s;",
		bindings, nil);
	MADQLExpectDiagnostic(unknownChildOutput.diagnostics, @[ @"E_FIELD" ], @"not_projected",
						  "unknown child output");

	MADQLBoundStatement *outerReference = MADQLBindExpectFailure(
		@"SELECT s.OrderCode FROM (SELECT a.OrderCode FROM alpha.Orders AS a WHERE s.AccountId = 1) AS s;",
		bindings, nil);
	MADQLExpectDiagnostic(outerReference.diagnostics, @[ @"E_FIELD", @"E_REFERENCE" ], nil,
						  "illegal outer reference");

	MADQLBoundStatement *duplicateOutput = MADQLBindExpectFailure(
		@"SELECT o.OrderCode AS Code, o.OrderDay AS code FROM alpha.Orders AS o;",
		bindings, nil);
	MADQLExpectDiagnostic(duplicateOutput.diagnostics, @[ @"E_DUPLICATE" ], nil,
						  "case-insensitive duplicate output");
}

static void testBinderWithAndParameterErrors(void) {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *forward = MADQLBindExpectFailure(
		@"WITH A AS (SELECT b.OrderCode FROM B AS b), B AS (SELECT o.OrderCode FROM alpha.Orders AS o) "
		@"SELECT a.OrderCode FROM A AS a ORDER BY a.OrderCode ASC;",
		bindings, nil);
	MADQLExpectDiagnostic(forward.diagnostics, @[ @"E_REFERENCE", @"E_CYCLE", @"E_BINDING", @"E_FIELD" ],
						  nil, "WITH forward reference");

	MADQLBoundStatement *selfReference = MADQLBindExpectFailure(
		@"WITH A AS (SELECT a.OrderCode FROM A AS a) SELECT a.OrderCode FROM A AS a;",
		bindings, nil);
	MADQLExpectDiagnostic(selfReference.diagnostics, @[ @"E_REFERENCE", @"E_CYCLE", @"E_BINDING", @"E_FIELD" ],
						  nil, "WITH self reference");

	MADQLBoundStatement *unused = MADQLBindExpectSuccess(
		@"WITH Unused AS (SELECT u.AccountId FROM alpha.Orders AS u) "
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		bindings, nil);
	MAD_PASS(unused.warnings.count > 0, "an unused WITH definition warns");
	BOOL sawUnused = NO;
	for (NSString *warning in unused.warnings) {
		if ([[warning lowercaseString] rangeOfString: @"unused"].location != NSNotFound) sawUnused = YES;
	}
	MAD_PASS(sawUnused, "the warning names the unused definition");
	MAD_PASS(unused.orderedNodes.count == 1, "the unused definition is not executed");
	MAD_PASS(unused.orderedNodes.lastObject.isRoot, "the reachable node is the root");
	for (MADQLBoundNode *node in unused.orderedNodes) {
		MAD_PASS(![node.name isEqualToString: @"Unused"], "the unused definition is absent from ordered nodes");
	}

	MADQLBoundStatement *used = MADQLBindExpectSuccess(
		@"WITH Detail AS (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) "
		@"SELECT d.OrderCode, d.AccountId FROM Detail AS d ORDER BY d.OrderCode ASC;",
		bindings, nil);
	MAD_PASS(used.orderedNodes.count == 2, "a used WITH adds the definition node");
	MADQLBoundNode *detail = used.orderedNodes[0];
	MADQLBoundNode *usedRoot = used.orderedNodes.lastObject;
	MAD_PASS_EQUAL(detail.name, @"Detail", "the definition node keeps its name");
	MAD_PASS(usedRoot.isRoot, "the used WITH root is last");
	MAD_PASS([usedRoot.dependencies containsObject: detail.nodeID], "the root depends on the definition");
	MAD_PASS_EQUAL(usedRoot.inputs[0].upstreamNodeID, detail.nodeID, "the input reads the definition node");
	MAD_PASS_EQUAL(usedRoot.inputs[0].withName, @"Detail", "the input names the WITH definition");

	MADQLBoundStatement *missing = MADQLBindExpectFailure(
		@"SELECT a.OrderCode FROM gamma.Orders AS a;", bindings, nil);
	MADQLExpectDiagnostic(missing.diagnostics, @[ @"E_BINDING" ], nil, "missing source binding");

	NSArray<MADQLDiagnostic *> *duplicateParameter = MADQLDiagnosticsForProgram(
		@"PARAMETER p TEXT; PARAMETER P TEXT NULL; "
		@"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = :p;",
		bindings, nil);
	MADQLExpectDiagnostic(duplicateParameter, @[ @"E_DUPLICATE" ], nil, "duplicate parameter declaration");
}

static void testBinderCatalogValidation(void) {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLTestCatalog *catalog = MADQLFixtureCatalog();
	MADQLBoundStatement *valid = MADQLBindExpectSuccess(MADQLExplicitProgram(), bindings, catalog);
	MAD_PASS(valid.catalogChecked, "a catalog bind is catalog-checked");
	MAD_PASS(!MADQLArrayContainsToken(valid.checksPending, @"physical-field"),
			 "catalog validation leaves no pending physical checks");
	NSArray<MADQueryColumn *> *columns = [valid.columnsByNodeID objectForKey: valid.rootNodeID];
	MAD_PASS(columns.count == 7, "the catalog bind reports seven root columns");
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	for (MADQueryColumn *column in columns) [keys addObject: column.key];
	MADQLExpectObjectsEqual(keys, (@[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ]),
							"catalog root column keys keep order");
	for (MADQueryColumn *column in columns) {
		MAD_PASS(column.kind != MADQueryValueKindUnknown, "catalog root column type is known: %s",
				 [column.key UTF8String]);
	}
	MAD_PASS(columns[0].kind == MADQueryValueKindText, "OrderCode is Text");
	MAD_PASS(columns[1].kind == MADQueryValueKindText, "OrderDay is Text");
	MAD_PASS(columns[2].kind == MADQueryValueKindText, "Item is Text");
	MAD_PASS(columns[3].kind == MADQueryValueKindInteger, "Qty is Integer");
	MAD_PASS(columns[4].kind == MADQueryValueKindNumber, "LineTotal is Number");
	MAD_PASS(columns[5].kind == MADQueryValueKindText, "Email is Text");
	MAD_PASS(columns[6].kind == MADQueryValueKindText, "Body is Text");

	MADQLBoundStatement *unknownField = MADQLBindExpectFailure(
		@"SELECT o.Nope FROM alpha.Orders AS o;", bindings, catalog);
	MADQLExpectDiagnostic(unknownField.diagnostics, @[ @"E_FIELD" ], nil, "unknown physical field");

	MADQLBoundStatement *unknownTable = MADQLBindExpectFailure(
		@"SELECT o.OrderCode FROM alpha.Missing AS o;", bindings, catalog);
	MADQLExpectDiagnostic(unknownTable.diagnostics, @[ @"E_BINDING", @"E_FIELD" ], nil, "unknown physical table");

	MADQLBoundStatement *typeMismatch = MADQLBindExpectFailure(
		@"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = o.OrderId;",
		bindings, catalog);
	MADQLExpectDiagnostic(typeMismatch.diagnostics, @[ @"E_TYPE" ], nil, "type mismatch");

	MADQLBoundStatement *ungrouped = MADQLBindExpectFailure(
		@"SELECT o.OrderCode, o.OrderDay, SUM(l.LineTotal) AS Total "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"GROUP BY o.OrderCode;",
		bindings, catalog);
	MADQLExpectDiagnostic(ungrouped.diagnostics, @[ @"E_TYPE" ], @"ungrouped_field", "ungrouped field");

	NSArray<MADQLDiagnostic *> *aggregateWithoutAlias = MADQLDiagnosticsForProgram(
		@"SELECT o.OrderCode, SUM(l.LineTotal) "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"GROUP BY o.OrderCode;",
		bindings, catalog);
	MADQLExpectDiagnostic(aggregateWithoutAlias, @[ @"E_SYNTAX" ], nil, "aggregate without alias");

	MADQLBoundStatement *starWithoutCatalog = MADQLBindExpectFailure(
		@"SELECT * FROM alpha.Orders AS o;", bindings, nil);
	MADQLExpectDiagnostic(starWithoutCatalog.diagnostics, @[ @"E_UNSUPPORTED" ], nil,
						  "star without catalog");

	MADQLBoundStatement *star = MADQLBindExpectSuccess(
		@"SELECT * FROM alpha.Orders AS o;", bindings, catalog);
	MAD_PASS(star.catalogChecked, "star expansion is catalog-checked");
	MADQLBoundNode *starRoot = [star.nodesByID objectForKey: star.rootNodeID];
	NSMutableArray<NSString *> *starKeys = [NSMutableArray array];
	for (MADQLBoundOutput *output in starRoot.outputs) [starKeys addObject: output.key];
	MADQLExpectObjectsEqual(starKeys, (@[ @"OrderId", @"OrderCode", @"OrderDay", @"AccountId" ]),
							"star expands in catalog order");
	for (MADQueryColumn *column in [star.columnsByNodeID objectForKey: star.rootNodeID]) {
		MAD_PASS(column.kind != MADQueryValueKindUnknown, "star column type is known: %s", [column.key UTF8String]);
	}

	MADQLBoundStatement *qualifiedStar = MADQLBindExpectSuccess(
		@"SELECT o.* FROM alpha.Orders AS o;", bindings, catalog);
	MADQLBoundNode *qualifiedRoot = [qualifiedStar.nodesByID objectForKey: qualifiedStar.rootNodeID];
	NSMutableArray<NSString *> *qualifiedKeys = [NSMutableArray array];
	for (MADQLBoundOutput *output in qualifiedRoot.outputs) [qualifiedKeys addObject: output.key];
	MADQLExpectObjectsEqual(qualifiedKeys, starKeys, "qualified star expands the same projection");
}

static void testPlanShapeWithoutConnecting(void) {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *bound = MADQLBindExpectSuccess(MADQLExplicitProgram(), bindings, nil);
	MAD_PASS(!bound.catalogChecked, "the structural bind is not catalog-checked");
	NSError *error = nil;
	MADQLPlan *directPlan = MADQLPlanForBoundStatement(bound, nil, &error);
	MAD_PASS(directPlan != nil, "the direct plan is built: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the direct plan succeeds without error");
	MAD_PASS(MADQLArrayContainsToken(directPlan.checksPending, @"physical-field"),
			 "the direct plan leaves physical-field pending");
	MAD_PASS(MADQLWarningsMentionFanout(directPlan.warnings), "the direct plan warns about fanout");
	MAD_PASS(directPlan.stages.count >= 3, "the direct plan has stages for every node");

	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{};
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
															 bindings: bindings
															 provider: provider
															  options: nil];
	MAD_PASS(provider.connectionCalls == 0, "constructing the executor connects nothing");
	error = nil;
	MADQLPlan *plan = [executor planWithCatalog: nil error: &error];
	MAD_PASS(plan != nil, "the executor nil-catalog plan is built: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the nil-catalog plan succeeds without error");
	MAD_PASS(provider.connectionCalls == 0, "planWithCatalog connects no source");
	MAD_PASS(MADQLArrayContainsToken(plan.checksPending, @"physical-field"),
			 "the nil-catalog plan leaves physical-field pending");
	MAD_PASS_EQUAL(plan.rootNodeID, bound.rootNodeID, "the plan root node ID matches the binder");
	MAD_PASS(MADQLWarningsMentionFanout(plan.warnings), "the plan warnings mention fanout or uniqueness");
	MAD_PASS_EQUAL([plan.sourceDrivers objectForKey: @"alpha"], @"sqlite3", "the alpha driver is sqlite3");
	MAD_PASS_EQUAL([plan.sourceDrivers objectForKey: @"beta"], @"sqlite3", "the beta driver is sqlite3");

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
		MADQLBoundNode *node = stage.nodeID != nil ? [bound.nodesByID objectForKey: stage.nodeID] : nil;
		if (node != nil && node.kind == MADQLBoundNodeKindSourceLocal) {
			sourceStages++;
			MAD_PASS(stage.kind == MADQLPlanStageKindSourceRead ||
					 stage.kind == MADQLPlanStageKindSyntheticScan,
					 "a child stage is a source read or synthetic scan");
			MAD_PASS_EQUAL(stage.sourceName, node.sourceName, "the stage names the child source");
			MAD_PASS_EQUAL(stage.driverToken, @"sqlite3", "the stage names the sqlite3 driver");
			MAD_PASS(stage.outputKeys.count > 0, "the source stage lists output keys");
			if ([node.sourceName isEqualToString: @"alpha"]) sawAlpha = YES;
			if ([node.sourceName isEqualToString: @"beta"]) sawBeta = YES;
		}
	}
	MAD_PASS(sourceStages >= 2, "the plan has a stage for both source-local children");
	MAD_PASS(rootStages >= 1, "the plan has a local root stage");
	MAD_PASS(sawLocalRoot, "the root stage is local");
	MAD_PASS(sawAlpha && sawBeta, "the plan names both child sources");

	MADQLTestProvider *catalogProvider = [[MADQLTestProvider alloc] init];
	catalogProvider.urls = @{};
	MADQLExecutor *catalogExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	bindings: bindings
																	provider: catalogProvider
																	 options: nil];
	MADQLTestCatalog *catalog = MADQLFixtureCatalog();
	error = nil;
	MADQLPlan *catalogPlan = [catalogExecutor planWithCatalog: catalog error: &error];
	MAD_PASS(catalogPlan != nil, "the catalog plan is built: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(catalogProvider.connectionCalls == 0, "the catalog plan connects no source");
	MADQLBoundStatement *checkedCatalog = [catalogExecutor checkWithCatalog: catalog];
	MAD_PASS(checkedCatalog.succeeded, "checkWithCatalog succeeds: %s",
			 [[checkedCatalog.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MAD_PASS(checkedCatalog.catalogChecked, "checkWithCatalog reports catalogChecked");
	MAD_PASS(catalogProvider.connectionCalls == 0, "checkWithCatalog connects no source");
	MADQLBoundStatement *checkedStructural = [executor checkWithCatalog: nil];
	MAD_PASS(checkedStructural.succeeded, "checkWithCatalog:nil succeeds");
	MAD_PASS(provider.connectionCalls == 0, "checkWithCatalog:nil connects no source");
}

#pragma mark - Executor

static void testExecutorSingleSourceAndNullPlacement(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o "
		@"WHERE o.AccountId >= 200 ORDER BY o.AccountId DESC, o.OrderCode ASC;",
		urls, provider, nil, &error);
	MAD_PASS(result != nil, "the single-source query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the single-source query leaves no error");
	MAD_PASS(provider.connectionCalls == 1, "one source connection is opened");
	MAD_PASS([provider connectionCallsForSource: @"alpha"] == 1, "alpha is connected once");
	MADQLExpectObjectsEqual(MADQLColumnKeys(result), (@[ @"OrderCode", @"AccountId" ]),
							"the single-source columns are OrderCode and AccountId");
	MAD_PASS(result.columns[0].kind == MADQueryValueKindText, "OrderCode is Text");
	MAD_PASS(result.columns[1].kind == MADQueryValueKindInteger, "AccountId is Integer");
	MAD_PASS(result.rowCount == 3, "the filtered query returns three rows");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(result), (@[ @"K-5|400", @"K-4|300", @"K-3|200" ]),
							"the filtered rows are ordered by AccountId DESC");

	MADQLTestProvider *renamedProvider = [[MADQLTestProvider alloc] init];
	renamedProvider.urls = urls;
	error = nil;
	MADQueryResult *renamed = MADQLExecuteProgramText(
		@"SELECT ord.OrderCode, ord.AccountId FROM alpha.Orders AS ord "
		@"WHERE ord.AccountId >= 200 ORDER BY ord.AccountId DESC, ord.OrderCode ASC;",
		urls, renamedProvider, nil, &error);
	MAD_PASS(renamed != nil, "the renamed alias query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MADQLExpectObjectsEqual(MADQLColumnKeys(renamed), (@[ @"OrderCode", @"AccountId" ]),
							"an alias rename keeps column keys");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(renamed), (@[ @"K-5|400", @"K-4|300", @"K-3|200" ]),
							"an alias rename keeps the result rows");

	MADQLTestProvider *emptyProvider = [[MADQLTestProvider alloc] init];
	emptyProvider.urls = urls;
	error = nil;
	MADQueryResult *emptyResult = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.AccountId = 999;",
		urls, emptyProvider, nil, &error);
	MAD_PASS(emptyResult != nil, "a zero-row query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(emptyResult.rowCount == 0, "a zero-row query has zero rows");
	MAD_PASS(emptyResult.rows.count == 0, "a zero-row query materializes no rows");
	MADQLExpectObjectsEqual(MADQLColumnKeys(emptyResult), (@[ @"OrderCode" ]),
							"a zero-row query keeps its column");

	MADQueryResult *first = MADQLExecuteProgramText(
		@"SELECT n.AccountId, n.Body FROM beta.Notes AS n ORDER BY n.Body DESC NULLS FIRST;",
		urls, provider, nil, &error);
	MAD_PASS(first != nil, "NULLS FIRST query succeeds");
	MADQLExpectObjectsEqual(MADQLColumnKeys(first), (@[ @"AccountId", @"Body" ]), "note columns are AccountId and Body");
	MAD_PASS(first.rowCount == 4, "the NULLS FIRST query returns four rows");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(first),
							(@[ @"300|NULL", @"100|note-c", @"100|note-b", @"100|note-a" ]),
							"DESC NULLS FIRST puts NULL first");

	error = nil;
	MADQueryResult *last = MADQLExecuteProgramText(
		@"SELECT n.AccountId, n.Body FROM beta.Notes AS n ORDER BY n.Body DESC NULLS LAST;",
		urls, provider, nil, &error);
	MAD_PASS(last != nil, "NULLS LAST query succeeds");
	MAD_PASS(last.rowCount == 4, "the NULLS LAST query returns four rows");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(last),
							(@[ @"100|note-c", @"100|note-b", @"100|note-a", @"300|NULL" ]),
							"DESC NULLS LAST puts NULL last");

	error = nil;
	MADQueryResult *byDefault = MADQLExecuteProgramText(
		@"SELECT n.AccountId, n.Body FROM beta.Notes AS n ORDER BY n.Body DESC;",
		urls, provider, nil, &error);
	MAD_PASS(byDefault != nil, "default placement query succeeds");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(byDefault),
							(@[ @"100|note-c", @"100|note-b", @"100|note-a", @"300|NULL" ]),
							"the default NULL placement is NULLS LAST");
}

static void testExecutorNestedFixture(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.maximumConnectionCalls = 2;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(MADQLExplicitProgram(), urls, provider, nil, &error);
	MAD_PASS(result != nil, "the nested fixture succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the nested fixture leaves no error");
	MAD_PASS(provider.connectionCalls == 2, "the nested fixture opens exactly two source connections");
	MAD_PASS(result.rowCount == 15, "the nested fixture returns 15 rows");
	MAD_PASS(result.rows.count == 15, "the nested fixture returns 15 materialized rows");
	MADQLExpectObjectsEqual(MADQLColumnKeys(result),
							(@[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ]),
							"the nested fixture keeps the seven projected columns in order");
	MAD_PASS(!MADQLResultHasColumnKey(result, @"AccountId"), "the hidden AccountId is not an output key");
	MAD_PASS(result.columns[3].kind == MADQueryValueKindInteger, "Qty is Integer");
	MAD_PASS(result.columns[4].kind == MADQueryValueKindNumber, "LineTotal is Number");
	MAD_PASS(result.columns[4].scale == 2, "LineTotal carries declared scale 2");
	MAD_PASS(result.columns[5].kind == MADQueryValueKindText, "Email is Text");
	MAD_PASS(result.columns[6].kind == MADQueryValueKindText, "Body is Text");

	NSMutableArray<NSString *> *orderCodes = [NSMutableArray array];
	for (NSArray *row in result.rows) {
		MAD_PASS([row[0] isKindOfClass: [NSString class]], "OrderCode is text");
		[orderCodes addObject: row[0]];
	}
	NSArray<NSString *> *expectedOrder = @[
		@"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1",
		@"K-2", @"K-2", @"K-2", @"K-3", @"K-4", @"K-5",
	];
	MADQLExpectObjectsEqual(orderCodes, expectedOrder, "rows are ordered by OrderCode ascending");
	MADQLExpectObjectsEqual(MADQLSortedRowStrings(result), MADQLExpectedNestedRowsSorted(),
							"the nested fixture matches the expected typed rows");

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
			MAD_PASS([cell isKindOfClass: [NSString class]], "K-1 LineTotal is a decimal string");
			MAD_PASS([k1Values containsObject: cell], "K-1 LineTotal is one of the expected strings: %s",
					 [[cell description] UTF8String] ?: "(nil)");
			k1Total = [k1Total decimalNumberByAdding: [NSDecimalNumber decimalNumberWithString: cell]];
		} else if ([code isEqualToString: @"K-3"]) {
			k3 = row;
		} else if ([code isEqualToString: @"K-4"]) {
			k4 = row;
		} else if ([code isEqualToString: @"K-5"]) {
			k5 = row;
		}
	}
	MAD_PASS(k1Count == 9, "K-1 fans out to nine rows");
	MAD_PASS([k1Total isEqualToNumber: [NSDecimalNumber decimalNumberWithString: @"600.00"]],
			 "the K-1 LineTotal sum is exactly 600.00");
	MAD_PASS_EQUAL(MADQueryStringAtScale(k1Total.stringValue, 2), @"600.00",
				   "the K-1 LineTotal sum formats at scale 2");
	MAD_PASS(k3 != nil && k4 != nil && k5 != nil, "K-3, K-4 and K-5 rows are present");
	MAD_PASS([k3[3] isKindOfClass: [NSNumber class]], "Qty is an integer number");
	MAD_PASS([k3[3] integerValue] == 1, "K-3 Tape quantity is 1");
	MAD_PASS_EQUAL(k3[2], @"Tape", "K-3 item is Tape");
	MAD_PASS_EQUAL(k3[3], @1, "K-3 Qty is 1");
	MAD_PASS_EQUAL(k3[4], @"15.00", "K-3 LineTotal is 15.00");
	MAD_PASS_EQUAL(k3[5], @"south@example.invalid", "K-3 email is south");
	MAD_PASS_EQUAL(k3[6], [NSNull null], "K-3 Body is NULL");
	MAD_PASS_EQUAL(k4[2], @"Clip", "K-4 item is Clip");
	MAD_PASS_EQUAL(k4[4], @"5.00", "K-4 LineTotal is 5.00");
	MAD_PASS_EQUAL(k4[5], @"west@example.invalid", "K-4 email is west");
	MAD_PASS_EQUAL(k4[6], [NSNull null], "K-4 Body is NULL");
	MAD_PASS_EQUAL(k5[2], @"Pin", "K-5 item is Pin");
	MAD_PASS_EQUAL(k5[4], @"7.00", "K-5 LineTotal is 7.00");
	MAD_PASS_EQUAL(k5[5], [NSNull null], "K-5 Email is NULL");
	MAD_PASS_EQUAL(k5[6], [NSNull null], "K-5 Body is NULL");

	MADQLTestProvider *abbreviatedProvider = [[MADQLTestProvider alloc] init];
	abbreviatedProvider.urls = urls;
	abbreviatedProvider.maximumConnectionCalls = 2;
	error = nil;
	MADQueryResult *abbreviated = MADQLExecuteProgramText(MADQLAbbreviatedProgram(), urls,
														  abbreviatedProvider, nil, &error);
	MAD_PASS(abbreviated != nil, "the abbreviated form succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(abbreviatedProvider.connectionCalls == 2, "the abbreviated form opens two connections");
	MAD_PASS(abbreviated.rowCount == 15, "the abbreviated form returns 15 rows");
	MAD_PASS(abbreviated.columns.count == result.columns.count, "the abbreviated form has the same columns");
	for (NSUInteger index = 0; index < result.columns.count; index++) {
		MADQueryColumn *expected = result.columns[index];
		MADQueryColumn *actual = abbreviated.columns[index];
		MAD_PASS_EQUAL(actual.key, expected.key, "the abbreviated column key matches");
		MAD_PASS(actual.kind == expected.kind, "the abbreviated column kind matches");
		MAD_PASS(actual.scale == expected.scale, "the abbreviated column scale matches");
	}
	MADQLExpectObjectsEqual(MADQLSortedRowStrings(abbreviated), MADQLSortedRowStrings(result),
							"the abbreviated form returns the same rows as the explicit form");
	MADQLExpectObjectsEqual(MADQLSortedRowStrings(abbreviated), MADQLExpectedNestedRowsSorted(),
							"the abbreviated form matches the expected fixture rows");
	MAD_PASS(!MADQLResultHasColumnKey(abbreviated, @"AccountId"), "the abbreviated form hides AccountId");
}

static void testExecutorChildQueriesAndEmptyChild(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *alphaChild = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.OrderDay, o.AccountId, l.Item, l.Qty, l.LineTotal "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"ORDER BY o.OrderCode ASC, l.Item ASC;",
		urls, provider, nil, &error);
	MAD_PASS(alphaChild != nil, "the alpha child query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(alphaChild.rowCount == 7, "the alpha child returns seven rows");
	MADQLExpectObjectsEqual(MADQLColumnKeys(alphaChild),
							(@[ @"OrderCode", @"OrderDay", @"AccountId", @"Item", @"Qty", @"LineTotal" ]),
							"the alpha child columns are ordered");
	MAD_PASS(alphaChild.columns[5].kind == MADQueryValueKindNumber, "alpha child LineTotal is Number");
	MAD_PASS(alphaChild.columns[5].scale == 2, "alpha child LineTotal has scale 2");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(alphaChild), (@[
		@"K-1|2026-02-01|100|Bolt|1|50.00",
		@"K-1|2026-02-01|100|Nut|2|120.00",
		@"K-1|2026-02-01|100|Washer|1|30.00",
		@"K-2|2026-02-02|100|Gasket|1|25.00",
		@"K-3|2026-02-03|200|Tape|1|15.00",
		@"K-4|2026-02-04|300|Clip|1|5.00",
		@"K-5|2026-02-05|400|Pin|1|7.00",
	]), "the alpha child returns the expected ordered rows");
	NSDecimalNumber *k1Total = [NSDecimalNumber zero];
	for (NSArray *row in alphaChild.rows) {
		if ([row[0] isEqualToString: @"K-1"]) {
			k1Total = [k1Total decimalNumberByAdding: [NSDecimalNumber decimalNumberWithString: row[5]]];
		}
	}
	MAD_PASS_EQUAL(MADQueryStringAtScale(k1Total.stringValue, 2), @"200.00",
				   "the alpha child K-1 LineTotal sum is 200.00");

	error = nil;
	MADQueryResult *betaChild = MADQLExecuteProgramText(
		@"SELECT a.AccountId, a.Email, n.Body FROM beta.Accounts AS a "
		@"LEFT OUTER JOIN beta.Notes AS n ON a.AccountId = n.AccountId "
		@"ORDER BY a.AccountId ASC, n.Body ASC;",
		urls, provider, nil, &error);
	MAD_PASS(betaChild != nil, "the beta child query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(betaChild.rowCount == 6, "the beta child returns six rows");
	MADQLExpectObjectsEqual(MADQLColumnKeys(betaChild), (@[ @"AccountId", @"Email", @"Body" ]),
							"the beta child columns are AccountId, Email, Body");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(betaChild), (@[
		@"100|north@example.invalid|note-a",
		@"100|north@example.invalid|note-b",
		@"100|north@example.invalid|note-c",
		@"200|south@example.invalid|NULL",
		@"300|west@example.invalid|NULL",
		@"500|orphan@example.invalid|NULL",
	]), "the beta child returns the expected ordered rows with NULL bodies");

	error = nil;
	MADQueryResult *emptyChild = MADQLExecuteProgramText(
		@"SELECT a.AccountId, a.Email, n.Body FROM beta.Accounts AS a "
		@"LEFT OUTER JOIN beta.EmptyNotes AS n ON a.AccountId = n.AccountId "
		@"ORDER BY a.AccountId ASC;",
		urls, provider, nil, &error);
	MAD_PASS(emptyChild != nil, "the empty-child query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(emptyChild.rowCount == 4, "the empty-child query returns all four accounts");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(emptyChild), (@[
		@"100|north@example.invalid|NULL",
		@"200|south@example.invalid|NULL",
		@"300|west@example.invalid|NULL",
		@"500|orphan@example.invalid|NULL",
	]), "the empty child produces NULL bodies for every account");
	for (NSArray *row in emptyChild.rows) {
		MAD_PASS_EQUAL(row[2], [NSNull null], "every empty-child Body is NULL");
	}
}

static void testExecutorThirdNestingLevel(void) {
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
	MAD_PASS(result != nil, "the third nesting level succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the third nesting level leaves no error");
	MAD_PASS(provider.connectionCalls == 2, "the third level still opens only two source connections");
	MAD_PASS(result.rowCount == 1, "the third level returns one row");
	MADQLExpectObjectsEqual(MADQLColumnKeys(result), (@[ @"OrderCode", @"Item", @"LineTotal", @"Email" ]),
							"the third level projects four columns");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(result),
							(@[ @"K-3|Tape|15.00|south@example.invalid" ]),
							"the third level returns the K-3 row");
}

static void testExecutorBoundaryTraceAndPositiveControl(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.maximumConnectionCalls = 2;
	MADQLStatement *statement = MADQLParseExpectSuccess(MADQLExplicitProgram());
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MAD_PASS(bound.succeeded, "the fixture binds for execution: %s",
			 [[bound.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
															 bindings: bindings
															 provider: provider
															  options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "the bounded execution succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the bounded execution leaves no error");
	MAD_PASS(provider.connectionCalls == 2, "the nested query opens exactly two connections");
	MAD_PASS([provider connectionCallsForSource: @"alpha"] == 1, "alpha is connected once");
	MAD_PASS([provider connectionCallsForSource: @"beta"] == 1, "beta is connected once");
	NSArray<MADQLExecutionRecord *> *trace = executor.executionTrace;
	MAD_PASS(trace.count == 3, "the trace has one record per node");
	MAD_PASS(executor.boundStatement != nil, "the executor retains the bound statement");
	BOOL sawAlpha = NO;
	BOOL sawBeta = NO;
	NSUInteger sourceRecords = 0;
	for (MADQLExecutionRecord *record in trace) {
		MAD_PASS(record.executed, "the trace record is marked executed");
		MAD_PASS(record.nodeID != nil, "the trace record has a node ID");
		if ([record.nodeID isEqualToString: bound.rootNodeID]) continue;
		sourceRecords++;
		MAD_PASS(record.nodeKind != MADQLBoundNodeKindLocal, "a non-root record is not local");
		MAD_PASS(record.sourceReads == 1, "a source node issues one source read");
		MAD_PASS(record.rowsMaterialized > 0, "a source node materializes rows");
		MAD_PASS(record.outputKeys.count > 0, "a source node lists output keys");
		if ([record.sourceName isEqualToString: @"alpha"]) {
			sawAlpha = YES;
			MAD_PASS(record.rowsMaterialized == 7, "the alpha child materializes seven rows");
		} else if ([record.sourceName isEqualToString: @"beta"]) {
			sawBeta = YES;
			MAD_PASS(record.rowsMaterialized == 6, "the beta child materializes six rows");
		} else {
			MAD_PASS(NO, "unexpected source record: %s", [record.sourceName UTF8String] ?: "(nil)");
		}
	}
	MAD_PASS(sourceRecords == 2, "the trace contains two source nodes");
	MAD_PASS(sawAlpha && sawBeta, "the trace contains both alpha and beta source nodes");
	MADQLExecutionRecord *rootRecord = trace.lastObject;
	MAD_PASS_EQUAL(rootRecord.nodeID, bound.rootNodeID, "the local root is last in the trace");
	MAD_PASS(rootRecord.nodeKind == MADQLBoundNodeKindLocal, "the root record is local");
	MAD_PASS(rootRecord.sourceReads == 0, "the local root issues zero source reads");
	MAD_PASS(rootRecord.rowsMaterialized == 15, "the local root materializes 15 rows");
	MAD_PASS(rootRecord.outputKeys.count > 0, "the local root lists output keys");
	MAD_PASS(rootRecord.sourceName == nil || rootRecord.sourceName.length == 0,
			 "the local root names no source");
	MAD_PASS(provider.connectionCalls == 2, "the parent never opens another source connection");

	MADQLTestProvider *missingProvider = [[MADQLTestProvider alloc] init];
	missingProvider.urls = @{ @"alpha": [urls objectForKey: @"alpha"] };
	MADQLExecutor *failing = [[MADQLExecutor alloc] initWithBoundStatement: bound
															  bindings: bindings
															  provider: missingProvider
															   options: nil];
	NSError *failure = nil;
	MADQueryResult *failedResult = [failing executeWithError: &failure];
	MAD_PASS(failedResult == nil, "a missing source fails execution");
	MAD_PASS(failure != nil, "a missing source reports an error");
	MAD_PASS_EQUAL(failure.domain, MADQLErrorDomain, "the failure uses MADQLErrorDomain");
	NSString *diagnosticCode = [failure.userInfo objectForKey: MADQLDiagnosticCodeErrorKey];
	BOOL allowed = [diagnosticCode isEqualToString: @"E_SOURCE"] || [diagnosticCode isEqualToString: @"E_BINDING"];
	MAD_PASS(allowed, "a missing source reports E_SOURCE or E_BINDING: %s",
			 [[failure description] UTF8String] ?: "(nil)");
	MAD_PASS(failure.code == MADQLErrorSource || failure.code == MADQLErrorBinding,
			 "the missing-source error code matches E_SOURCE or E_BINDING");
}

static void testExecutorLimits(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	NSError *error = nil;

	MADQLExecutionOptions *rowOptions = [[MADQLExecutionOptions alloc] init];
	rowOptions.maximumRows = 2;
	MADQLTestProvider *rowProvider = [[MADQLTestProvider alloc] init];
	rowProvider.urls = urls;
	MADQueryResult *rowResult = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, rowProvider, rowOptions, &error);
	MAD_PASS(rowResult == nil, "the row ceiling rejects a larger result");
	MAD_PASS(error != nil, "the row ceiling reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the row ceiling uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorLimit, "the row ceiling is MADQLErrorLimit");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_LIMIT",
				   "the row ceiling diagnostic code is E_LIMIT");
	MAD_PASS([[error.userInfo objectForKey: MADQLDiagnosticsErrorKey] count] > 0,
			 "the row ceiling error carries diagnostics");

	MADQLExecutionOptions *cancelOptions = [[MADQLExecutionOptions alloc] init];
	[cancelOptions cancel];
	MAD_PASS(cancelOptions.cancelled, "the options report cancellation");
	MADQLTestProvider *cancelProvider = [[MADQLTestProvider alloc] init];
	cancelProvider.urls = urls;
	error = nil;
	MADQueryResult *cancelled = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, cancelProvider, cancelOptions, &error);
	MAD_PASS(cancelled == nil, "a cancelled execution returns no result");
	MAD_PASS(error != nil, "a cancelled execution reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "cancellation uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorCancelled, "cancellation is MADQLErrorCancelled");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_CANCELLED",
				   "the cancellation diagnostic code is E_CANCELLED");

	MADQLExecutionOptions *tempOptions = [[MADQLExecutionOptions alloc] init];
	tempOptions.maximumTemporaryBytes = 1;
	MADQLTestProvider *tempProvider = [[MADQLTestProvider alloc] init];
	tempProvider.urls = urls;
	error = nil;
	MADQueryResult *tempResult = MADQLExecuteProgramText(MADQLExplicitProgram(), urls, tempProvider, tempOptions, &error);
	MAD_PASS(tempResult == nil, "a one-byte temporary budget fails execution");
	MAD_PASS(error != nil, "the temporary budget reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the temporary budget uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorLimit, "the temporary budget is MADQLErrorLimit");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_LIMIT",
				   "the temporary budget diagnostic code is E_LIMIT");
}

static void testExecutorBudgetsPerNodeAndStreaming(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	NSError *error = nil;

	MADQLExecutionOptions *exactRows = [[MADQLExecutionOptions alloc] init];
	exactRows.maximumRows = 5;
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	MADQueryResult *exact = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, exactRows, &error);
	MAD_PASS(exact != nil, "five rows pass an exact five-row ceiling");
	MAD_PASS(error == nil, "the exact row ceiling leaves no error");
	MAD_PASS(exact.rowCount == 5, "the exact row ceiling returns five rows");

	MADQLExecutionOptions *oneOverRows = [[MADQLExecutionOptions alloc] init];
	oneOverRows.maximumRows = 4;
	MADQLTestProvider *oneOverProvider = [[MADQLTestProvider alloc] init];
	oneOverProvider.urls = urls;
	error = nil;
	MADQueryResult *oneOver = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, oneOverProvider, oneOverRows, &error);
	MAD_PASS(oneOver == nil, "four rows refuse a five-row result");
	MAD_PASS(error != nil && error.code == MADQLErrorLimit, "one over the row ceiling is E_LIMIT");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_LIMIT",
				   "the row ceiling diagnostic code is E_LIMIT");

	MADQLExecutionOptions *perNodeRows = [[MADQLExecutionOptions alloc] init];
	perNodeRows.maximumRows = 5;
	MADQLTestProvider *composedProvider = [[MADQLTestProvider alloc] init];
	composedProvider.urls = urls;
	error = nil;
	MADQueryResult *composed = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, a.Email FROM alpha.Orders AS o "
		@"LEFT OUTER JOIN beta.Accounts AS a ON o.AccountId = a.AccountId "
		@"ORDER BY o.OrderCode ASC;",
		urls, composedProvider, perNodeRows, &error);
	MAD_PASS(composed != nil, "two leaves with 5 + 4 rows pass a per-node ceiling of 5");
	MAD_PASS(composed.rowCount == 5, "the composed per-node query returns five rows");
	MAD_PASS(error == nil, "the composed per-node query leaves no error");

	MADQLExecutionOptions *expandedRows = [[MADQLExecutionOptions alloc] init];
	expandedRows.maximumRows = 20;
	MADQLTestProvider *expandedProvider = [[MADQLTestProvider alloc] init];
	expandedProvider.urls = urls;
	error = nil;
	MADQueryResult *expanded = MADQLExecuteProgramText(
		@"SELECT x.OrderCode AS OrderCode, y.Email AS Email "
		@"FROM (SELECT o.OrderCode AS OrderCode, o.AccountId AS AccountId FROM alpha.Orders AS o) AS x "
		@"INNER JOIN (SELECT a.AccountId AS AccountId, a.Email AS Email FROM beta.Accounts AS a) AS y "
		@"ON x.AccountId >= 0 AND y.AccountId >= 0;",
		urls, expandedProvider, expandedRows, &error);
	MAD_PASS(expanded != nil, "a twenty-row local expansion passes a twenty-row ceiling");
	MAD_PASS(expanded.rowCount == 20, "the local expansion returns twenty rows");
	MADQLExecutionOptions *expandedOver = [[MADQLExecutionOptions alloc] init];
	expandedOver.maximumRows = 19;
	MADQLTestProvider *expandedOverProvider = [[MADQLTestProvider alloc] init];
	expandedOverProvider.urls = urls;
	error = nil;
	MADQueryResult *expandedRefused = MADQLExecuteProgramText(
		@"SELECT x.OrderCode AS OrderCode, y.Email AS Email "
		@"FROM (SELECT o.OrderCode AS OrderCode, o.AccountId AS AccountId FROM alpha.Orders AS o) AS x "
		@"INNER JOIN (SELECT a.AccountId AS AccountId, a.Email AS Email FROM beta.Accounts AS a) AS y "
		@"ON x.AccountId >= 0 AND y.AccountId >= 0;",
		urls, expandedOverProvider, expandedOver, &error);
	MAD_PASS(expandedRefused == nil, "a twenty-row local expansion is refused at nineteen");
	MAD_PASS(error != nil && error.code == MADQLErrorLimit, "the expanded row refusal is E_LIMIT");

	MADQLExecutionOptions *exactBytes = [[MADQLExecutionOptions alloc] init];
	exactBytes.maximumBytes = 15;
	MADQLTestProvider *byteProvider = [[MADQLTestProvider alloc] init];
	byteProvider.urls = urls;
	error = nil;
	MADQueryResult *byteExact = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, byteProvider, exactBytes, &error);
	MAD_PASS(byteExact != nil, "fifteen value bytes pass an exact fifteen-byte ceiling");
	MADQLExecutionOptions *oneOverBytes = [[MADQLExecutionOptions alloc] init];
	oneOverBytes.maximumBytes = 14;
	MADQLTestProvider *overByteProvider = [[MADQLTestProvider alloc] init];
	overByteProvider.urls = urls;
	error = nil;
	MADQueryResult *byteOver = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, overByteProvider, oneOverBytes, &error);
	MAD_PASS(byteOver == nil, "fourteen value bytes refuse fifteen bytes");
	MAD_PASS(error != nil && error.code == MADQLErrorLimit, "one byte over the ceiling is E_LIMIT");

	MADQLStatement *statement = MADQLParseExpectSuccess(MADQLExplicitProgram());
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MADQLTestProvider *probeProvider = [[MADQLTestProvider alloc] init];
	probeProvider.urls = urls;
	MADQLExecutionOptions *probeOptions = [[MADQLExecutionOptions alloc] init];
	probeOptions.maximumTemporaryBytes = 64ull * 1024 * 1024;
	MADQLExecutor *probe = [[MADQLExecutor alloc] initWithBoundStatement: bound
																bindings: bindings
																provider: probeProvider
																 options: probeOptions];
	error = nil;
	MADQueryResult *probeResult = [probe executeWithError: &error];
	MAD_PASS(probeResult != nil, "the temporary workspace probe executes: %s",
			 [[error description] UTF8String] ?: "(no error)");
	unsigned long long peak = [probe testingPeakWorkspaceBytes];
	MAD_PASS(peak > 0, "the workspace probe records a positive peak");
	MADQLTestProvider *exactProvider = [[MADQLTestProvider alloc] init];
	exactProvider.urls = urls;
	MADQLExecutionOptions *exactTemp = [[MADQLExecutionOptions alloc] init];
	exactTemp.maximumTemporaryBytes = peak;
	MADQLExecutor *exactExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	   bindings: bindings
																	   provider: exactProvider
																		options: exactTemp];
	error = nil;
	MAD_PASS([exactExecutor executeWithError: &error] != nil,
			 "the exact workspace ceiling passes: %s", [[error description] UTF8String] ?: "(no error)");
	MADQLTestProvider *overProvider = [[MADQLTestProvider alloc] init];
	overProvider.urls = urls;
	MADQLExecutionOptions *overTemp = [[MADQLExecutionOptions alloc] init];
	overTemp.maximumTemporaryBytes = peak - 1;
	MADQLExecutor *overExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	  bindings: bindings
																	  provider: overProvider
																	   options: overTemp];
	error = nil;
	MAD_PASS([overExecutor executeWithError: &error] == nil,
			 "one byte below the workspace peak fails");
	MAD_PASS(error != nil && error.code == MADQLErrorLimit,
			 "the temporary workspace refusal is E_LIMIT");

	NSDictionary<NSString *, NSURL *> *bigURLs = MADQLBigFixture(3000, @"big-stream.sqlite3");
	MADQLTestProvider *bigProvider = [[MADQLTestProvider alloc] init];
	bigProvider.urls = bigURLs;
	error = nil;
	MADQueryResult *streamed = MADQLExecuteProgramText(
		@"SELECT a.id AS id, a.label AS label FROM big.Big AS a ORDER BY a.id ASC;",
		bigURLs, bigProvider, nil, &error);
	MAD_PASS(streamed != nil, "a 3000-row streamed source query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(streamed.rowCount == 3000, "the streamed source query returns 3000 rows");
	MAD_PASS(streamed.returned == 3000, "the streamed source query reports 3000 returned rows");
	NSArray *first = [streamed rowAtIndex: 0];
	NSArray *last = [streamed rowAtIndex: 2999];
	MAD_PASS(first != nil && last != nil, "the lazy streamed rows are readable at both ends");
	MAD_PASS_EQUAL([first objectAtIndex: 0], @1, "the first streamed row id is 1");
	MAD_PASS_EQUAL([last objectAtIndex: 0], @3000, "the last streamed row id is 3000");
	MAD_PASS([streamed rowAtIndex: 3000] == nil, "a row index past the end is nil");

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
	MAD_PASS(values != nil, "the empty-versus-null query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(values.rowCount == 4, "the empty-versus-null query returns four rows");
	MAD_PASS_EQUAL(values.rows[0][1], @"", "row 1 keeps the empty string distinct from NULL");
	MAD_PASS_EQUAL(values.rows[1][1], [NSNull null], "row 2 keeps NULL distinct from an empty string");
	MAD_PASS_EQUAL(values.rows[2][1], @"", "row 3 keeps an empty string");
	MAD_PASS_EQUAL(values.rows[2][2], @"", "row 3 keeps a second empty string");
	MAD_PASS_EQUAL(values.rows[3][2], [NSNull null], "row 4 keeps a trailing NULL");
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
	MAD_PASS(badResult == nil, "malformed numeric source text is refused");
	MAD_PASS(error != nil && error.code == MADQLErrorUnrepresentable,
			 "malformed numeric source text is E_UNREPRESENTABLE");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE",
				   "malformed numeric source text diagnostic code is E_UNREPRESENTABLE");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLReasonErrorKey], @"numeric_loss",
				   "malformed numeric source text reason is numeric_loss");
}


static void testExecutorTypedParameters(void) {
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
	MAD_PASS(sourceResult != nil, "the typed parameter query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(sourceResult.rowCount == 1, "the typed parameter query returns one row");
	MAD_PASS(sourceResult.columns.count == 10, "the typed parameter query returns ten columns");
	NSArray *sourceRow = sourceResult.rows.firstObject;
	MAD_PASS_EQUAL(sourceRow[0], @"K-3", "the row is OrderCode K-3");
	MAD_PASS_EQUAL(sourceRow[1], @3, "the INTEGER parameter is 3");
	MAD_PASS_EQUAL(sourceRow[2], @"12.50", "the DECIMAL parameter is normalized to its scale");
	MAD_PASS_EQUAL(sourceRow[3], @"K-3", "the TEXT parameter is K-3");
	MAD_PASS_EQUAL(sourceRow[4], @YES, "the BOOLEAN parameter is true");
	MAD_PASS_EQUAL(sourceRow[5], @"2026-02-28", "the DATE parameter is preserved");
	MAD_PASS_EQUAL(sourceRow[6], @"23:59:59.125", "the TIME parameter is preserved");
	MAD_PASS_EQUAL(sourceRow[7], @"2026-02-28T23:59:59", "the TIMESTAMP parameter is preserved");
	MAD_PASS_EQUAL(sourceRow[8], @"2026-02-28T23:59:59+05:30", "the TIMESTAMPTZ parameter is preserved");
	MAD_PASS_EQUAL(sourceRow[9], [NSNull null], "the nullable parameter is SQL NULL");

	MADQLTestProvider *localProvider = [[MADQLTestProvider alloc] init];
	localProvider.urls = urls;
	MADQLExecutionOptions *localOptions = [[MADQLExecutionOptions alloc] init];
	localOptions.parameterValues = @{ @"amount": @"12.5", @"code": @"K-3", @"flag": @NO, @"note": [NSNull null] };
	error = nil;
	MADQueryResult *localResult = MADQLExecuteProgramText(
		@"PARAMETER amount DECIMAL(12, 2); PARAMETER code TEXT; PARAMETER flag BOOLEAN; PARAMETER note TEXT NULL; "
		@"SELECT x.OrderCode AS OrderCode, :amount AS Amount, :code AS Code, :flag AS Flag, :note AS Note "
		@"FROM (SELECT o.OrderId AS OrderId, o.OrderCode AS OrderCode FROM alpha.Orders AS o) AS x "
		@"WHERE x.OrderId = 3 AND :code = x.OrderCode ORDER BY x.OrderCode ASC;",
		urls, localProvider, localOptions, &error);
	MAD_PASS(localResult != nil, "the local typed parameter query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(localResult.rowCount == 1, "the local typed parameter query returns one row");
	NSArray *localRow = localResult.rows.firstObject;
	MAD_PASS_EQUAL(localRow[1], @"12.50", "local DECIMAL parameter is normalized");
	MAD_PASS_EQUAL(localRow[2], @"K-3", "local TEXT parameter is K-3");
	MAD_PASS_EQUAL(localRow[3], @NO, "local BOOLEAN parameter is false");
	MAD_PASS_EQUAL(localRow[4], [NSNull null], "local nullable parameter is SQL NULL");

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
	MAD_PASS(rangeResult != nil, "the decimal range parameter query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(rangeResult),
							(@[ @"Bolt|50.00", @"Gasket|25.00", @"Washer|30.00" ]),
							"the decimal range and repeated parameter references are exact");

	MADQLExecutionOptions *badOptions = [[MADQLExecutionOptions alloc] init];
	badOptions.parameterValues = @{ @"i": @1 };
	MADQLTestProvider *badProvider = [[MADQLTestProvider alloc] init];
	badProvider.urls = urls;
	error = nil;
	MADQueryResult *missing = MADQLExecuteProgramText(typesProgram, urls, badProvider, badOptions, &error);
	MAD_PASS(missing == nil, "a missing parameter binding is refused");
	MAD_PASS(error != nil && error.code == MADQLErrorBinding, "a missing parameter is E_BINDING");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLReasonErrorKey], @"missing_parameter",
				   "the missing parameter reason is missing_parameter");
	MAD_PASS(badProvider.connectionCalls == 0, "missing parameter validation precedes source connections");
	MADQLExecutionOptions *badTypeOptions = [[MADQLExecutionOptions alloc] init];
	badTypeOptions.parameterValues = @{ @"i": @"1", @"amount": @"1.00", @"code": @"K-1", @"flag": @YES,
		@"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00",
		@"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] };
	MADQLTestProvider *badTypeProvider = [[MADQLTestProvider alloc] init];
	badTypeProvider.urls = urls;
	error = nil;
	MADQueryResult *typeMismatch = MADQLExecuteProgramText(typesProgram, urls, badTypeProvider, badTypeOptions, &error);
	MAD_PASS(typeMismatch == nil, "a type mismatch is refused");
	MAD_PASS(error != nil && error.code == MADQLErrorType, "a type mismatch is E_TYPE");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLReasonErrorKey], @"type_mismatch",
				   "the type mismatch reason is type_mismatch");
	MAD_PASS(badTypeProvider.connectionCalls == 0, "type mismatch validation precedes source connections");
	MADQLExecutionOptions *scaleOptions = [[MADQLExecutionOptions alloc] init];
	scaleOptions.parameterValues = @{ @"i": @1, @"amount": @"1.234", @"code": @"K-1", @"flag": @YES,
		@"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00",
		@"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] };
	MADQLTestProvider *scaleProvider = [[MADQLTestProvider alloc] init];
	scaleProvider.urls = urls;
	error = nil;
	MADQueryResult *scaleOverflow = MADQLExecuteProgramText(typesProgram, urls, scaleProvider, scaleOptions, &error);
	MAD_PASS(scaleOverflow == nil, "an over-scale decimal parameter is refused");
	MAD_PASS(error != nil && error.code == MADQLErrorUnrepresentable, "a decimal scale overflow is E_UNREPRESENTABLE");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLReasonErrorKey], @"numeric_loss",
				   "the decimal scale overflow reason is numeric_loss");

	MADQLStatement *statement = MADQLParseExpectSuccess(
		@"PARAMETER code TEXT; SELECT o.OrderCode AS OrderCode FROM alpha.Orders AS o "
		@"WHERE o.OrderCode = :code ORDER BY o.OrderCode ASC;");
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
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
	MAD_PASS(traceResult != nil, "the parameterized trace query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MADQLExecutionRecord *sourceRecord = nil;
	for (MADQLExecutionRecord *record in executor.executionTrace) {
		if (record.sourceSQL.length > 0) { sourceRecord = record; break; }
	}
	MAD_PASS(sourceRecord != nil, "the parameterized query records a source trace");
	MAD_PASS([sourceRecord.sourceSQL rangeOfString: @"?"].location != NSNotFound,
			 "the trace SQL shows a parameter placeholder");
	MAD_PASS([sourceRecord.sourceSQL rangeOfString: @"K-3-secret"].location == NSNotFound,
			 "the trace SQL does not expose the parameter value");
}

static void testExecutorGroupByQuotedAndPaging(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *grouped = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, SUM(l.LineTotal) AS Total "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"GROUP BY o.OrderCode ORDER BY o.OrderCode ASC;",
		urls, provider, nil, &error);
	MAD_PASS(grouped != nil, "the grouped sum query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(grouped.rowCount == 5, "the grouped sum returns five rows");
	MADQLExpectObjectsEqual(MADQLColumnKeys(grouped), (@[ @"OrderCode", @"Total" ]),
							"the grouped columns are OrderCode and Total");
	MAD_PASS(grouped.columns[0].kind == MADQueryValueKindText, "the grouped OrderCode is Text");
	MAD_PASS(grouped.columns[1].kind == MADQueryValueKindNumber, "the SUM output is Number");
	MAD_PASS(grouped.columns[1].scale == 2, "the SUM output has scale 2");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(grouped), (@[
		@"K-1|200.00",
		@"K-2|25.00",
		@"K-3|15.00",
		@"K-4|5.00",
		@"K-5|7.00",
	]), "the grouped sums are exact decimal strings");

	MADQLTestProvider *qualifiedProvider = [[MADQLTestProvider alloc] init];
	qualifiedProvider.urls = urls;
	error = nil;
	MADQueryResult *qualified = MADQLExecuteProgramText(
		@"SELECT alpha.Orders.OrderCode FROM alpha.Orders ORDER BY alpha.Orders.OrderCode ASC;",
		urls, qualifiedProvider, nil, &error);
	MAD_PASS(qualified != nil, "the unaliased qualified query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(qualified.columns.count == 1, "the qualified query returns one column");
	MAD_PASS_EQUAL(qualified.columns[0].key, @"OrderCode", "the qualified column key is OrderCode");
	MAD_PASS(qualified.columns[0].kind == MADQueryValueKindText, "the qualified column is Text");
	MAD_PASS(qualified.rowCount == 5, "the qualified query returns five rows");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(qualified),
							(@[ @"K-1", @"K-2", @"K-3", @"K-4", @"K-5" ]),
							"the qualified query returns ordered order codes");

	MADQLTestProvider *quotedProvider = [[MADQLTestProvider alloc] init];
	quotedProvider.urls = urls;
	error = nil;
	MADQueryResult *quoted = MADQLExecuteProgramText(
		@"SELECT q.\"total.amount\" AS amount, q.\"select\" AS \"select\" "
		@"FROM alpha.\"Order.Table\" AS q;",
		urls, quotedProvider, nil, &error);
	MAD_PASS(quoted != nil, "the quoted identifier query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(quoted.columns.count == 2, "the quoted query returns two columns");
	MADQLExpectObjectsEqual(MADQLColumnKeys(quoted), (@[ @"amount", @"select" ]),
							"the quoted query decodes keys");
	MAD_PASS(quoted.columns[0].kind == MADQueryValueKindNumber, "the quoted decimal is Number");
	MAD_PASS(quoted.columns[0].scale == 2, "the quoted decimal has scale 2");
	MAD_PASS(quoted.columns[1].kind == MADQueryValueKindText, "the quoted keyword column is Text");
	MAD_PASS(quoted.rowCount == 1, "the quoted query returns one row");
	MAD_PASS([quoted.rows[0][0] isKindOfClass: [NSString class]], "the quoted decimal value is a string");
	MAD_PASS_EQUAL(quoted.rows[0][0], @"12.50", "the quoted decimal value is 12.50");
	MAD_PASS_EQUAL(quoted.rows[0][1], @"yes", "the quoted keyword column value is yes");

	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	options.pageOffset = 1;
	options.pageLimit = 2;
	error = nil;
	MADQueryResult *paged = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, options, &error);
	MAD_PASS(paged != nil, "the paged query succeeds: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(paged.rowCount == 5, "paging keeps the total row count");
	MAD_PASS(paged.returned == 2, "paging returns the requested two rows");
	MAD_PASS(paged.rows.count == 2, "paging returns two materialized rows");
	MADQLExpectObjectsEqual(MADQLColumnKeys(paged), (@[ @"OrderCode", @"AccountId" ]),
							"paging keeps the columns");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(paged), (@[ @"K-2|100", @"K-3|200" ]),
							"paging returns the requested ordered slice");

	MADQLExecutionOptions *tailOptions = [[MADQLExecutionOptions alloc] init];
	tailOptions.pageOffset = 4;
	tailOptions.pageLimit = 10;
	error = nil;
	MADQueryResult *tail = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, tailOptions, &error);
	MAD_PASS(tail != nil, "the tail page query succeeds");
	MAD_PASS(tail.rowCount == 5, "the tail page keeps the total row count");
	MAD_PASS(tail.rows.count == 1, "the tail page returns one row");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(tail), (@[ @"K-5|400" ]),
							"the tail page returns the last row");
}

static void testExecutorBlockingLocalQueryCancellationAndTimeout(void) {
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
	MAD_PASS(smallResult != nil, "the control blocking query completes: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the control blocking query leaves no error");
	MAD_PASS(smallResult.rowCount == 1, "the control returns one row");
	MAD_PASS_EQUAL(MADQLColumnKeys(smallResult), (@[ @"Total" ]), "the control projects Total");
	MAD_PASS_EQUAL(smallResult.rows[0][0], @(88560), "the control count is correct");
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the control workspace directory was removed: %s",
				 [name UTF8String] ?: "(nil)");
	}

	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(1200, @"big-slow.sqlite3");
	MADQLStatement *statement = MADQLParseExpectSuccess(blockingQuery);
	MAD_NEED(statement != nil, @"the blocking query parses");
	if (statement == nil) return;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MAD_NEED(bound.succeeded, @"the blocking query binds");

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
	NSTimeInterval cancelElapsed = enteredLocalStep ? MADQLTestMonotonicTime() - cancelRequestedAt : 1000.0;
	after = MADQLTemporaryEntryNames();
	MAD_PASS(enteredLocalStep, "the cancellation was requested during the local query");
	MAD_PASS(cancelled == nil, "the cancelled blocking local query returns no result");
	MAD_PASS(error != nil, "the cancelled blocking local query reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "cancellation uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorCancelled, "cancellation is MADQLErrorCancelled");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_CANCELLED",
				   "the cancellation diagnostic code is E_CANCELLED");
	MAD_PASS(cancelElapsed < 2.0, "cancellation stopped the blocking local query promptly");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the cancelled workspace directory was removed: %s",
				 [name UTF8String] ?: "(nil)");
	}

	MADQLTestProvider *retryProvider = [[MADQLTestProvider alloc] init];
	retryProvider.urls = smallURLs;
	before = MADQLTemporaryEntryNames();
	error = nil;
	MADQueryResult *retried = MADQLExecuteProgramText(blockingQuery, smallURLs, retryProvider, nil, &error);
	MAD_PASS(retried != nil, "the immediate retry succeeds: %s", [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the retry leaves no error");
	MAD_PASS_EQUAL(retried.rows[0][0], @(88560), "the retry result is correct");
	after = MADQLTemporaryEntryNames();
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the retry workspace directory was removed: %s",
				 [name UTF8String] ?: "(nil)");
	}

	// Preparation runs before the local statement is ready; a generous pre-arm
	// budget keeps setup from consuming the 0.5 s deadline, which is armed when
	// the step is ready.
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
		? MADQLTestMonotonicTime() - timeoutHookReturnedAt : 1000.0;
	NSTimeInterval timeoutElapsed = MADQLTestMonotonicTime() - timeoutStart;
	after = MADQLTemporaryEntryNames();
	MAD_PASS(enteredTimeoutStep, "the timeout expired around the local query");
	MAD_PASS(timedOut == nil, "the timed-out blocking local query returns no result");
	MAD_PASS(error != nil, "the timed-out blocking local query reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "timeout uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorTimeout, "timeout is MADQLErrorTimeout");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_TIMEOUT",
				   "the timeout diagnostic code is E_TIMEOUT");
	MAD_PASS(timeoutAfterHook < 2.0, "the timeout stopped the blocking local query promptly after the step began");
	MAD_PASS(timeoutElapsed < 5.0, "the timeout stopped the blocking local query promptly");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the timed-out workspace directory was removed: %s",
				 [name UTF8String] ?: "(nil)");
	}
}

static void testExecutorSourceQueryCancellationDuringSQLiteStep(void) {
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
	MAD_PASS(MADQLTestProbeIsEntered(), "the test SQLite function ran inside sqlite3_step");
	MAD_PASS(canceller.observedOperation, "the cancellation was requested during SQLite execution");
	MAD_PASS(probeCompleted && canceller.completed, "the probe canceller completed");
	MAD_PASS(result == nil, "the cancelled source query returns no result");
	MAD_PASS(error != nil, "the cancelled source query reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "source cancellation uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorCancelled, "source cancellation is MADQLErrorCancelled");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_CANCELLED",
				   "the source cancellation diagnostic code is E_CANCELLED");
	NSTimeInterval elapsed = MADQLTestMonotonicTime() - canceller.cancelRequestedAt;
	MAD_PASS(elapsed < 2.0, "the interrupt stopped the in-flight source statement promptly");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the source-cancelled workspace directory was removed: %s",
				 [name UTF8String] ?: "(nil)");
	}
}

static void testExecutorLocalTimeoutDetectsIneffectiveInterrupt(void) {
	NSString *blockingQuery =
		@"SELECT COUNT(*) AS Total FROM "
		@"(SELECT id FROM big.Big) AS a "
		@"INNER JOIN (SELECT id FROM big.Big) AS b ON a.id <= b.id "
		@"INNER JOIN (SELECT id FROM big.Big) AS c ON b.id <= c.id;";
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(500, @"big-positive.sqlite3");
	MADQLStatement *statement = MADQLParseExpectSuccess(blockingQuery);
	MAD_NEED(statement != nil, @"the positive control query parses");
	if (statement == nil) return;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MAD_NEED(bound.succeeded, @"the positive control query binds");

	// Preparation precedes the local step and can take longer than the measured
	// deadline under load.  Arm the 0.5 s deadline deterministically when the
	// local step is ready so readiness never races the deadline.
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
	NSTimeInterval normalAfterHook = normalHookAt > 0 ? MADQLTestMonotonicTime() - normalHookAt : 1000.0;
	MAD_PASS(normalHookAt > 0, "the normal timeout reached the local sqlite3_step hook");
	MAD_PASS(normalTimeout == nil, "the normal timeout returns no result");
	MAD_PASS(error != nil && error.code == MADQLErrorTimeout, "the normal timeout reports E_TIMEOUT");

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
	NSTimeInterval suppressedAfterHook = suppressedHookAt > 0 ? MADQLTestMonotonicTime() - suppressedHookAt : 1000.0;
	MAD_PASS(suppressedHookAt > 0, "the positive control timeout reached the local sqlite3_step hook");
	MAD_PASS(suppressedTimeout == nil, "the suppressed timeout returns no result");
	MAD_PASS(error != nil && error.code == MADQLErrorTimeout, "the suppressed timeout reports E_TIMEOUT");
	MAD_PASS(suppressedAfterHook > 0.2, "the positive control runs the full blocking scan without an interrupt");
	MAD_PASS(normalAfterHook < suppressedAfterHook * 0.5,
			 "the bounded-cancellation assertion detects an ineffective interrupt");
}

static void testExecutorTimeoutDeadlineIncludesPreparation(void) {
	NSString *blockingQuery =
		@"SELECT COUNT(*) AS Total FROM "
		@"(SELECT id FROM big.Big) AS a "
		@"INNER JOIN (SELECT id FROM big.Big) AS b ON a.id <= b.id "
		@"INNER JOIN (SELECT id FROM big.Big) AS c ON b.id <= c.id;";
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(500, @"big-timeout-preparation.sqlite3");
	MADQLStatement *statement = MADQLParseExpectSuccess(blockingQuery);
	MAD_NEED(statement != nil, @"the deadline preparation query parses");
	if (statement == nil) return;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MAD_NEED(bound.succeeded, @"the deadline preparation query binds");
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
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSTimeInterval start = MADQLTestMonotonicTime();
	NSError *error = nil;
	MADQueryResult *result = [timeoutExecutor executeWithError: &error];
	NSTimeInterval elapsed = MADQLTestMonotonicTime() - start;
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	MAD_PASS(result == nil, "an operation whose preparation exceeds the deadline returns no result");
	MAD_PASS(error != nil, "the preparation deadline reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the preparation deadline uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorTimeout, "the preparation deadline is MADQLErrorTimeout");
	MAD_PASS(!reachedLocalStep, "the deadline expired during preparation before the local step");
	MAD_PASS(elapsed < 5.0, "the preparation deadline stopped the operation promptly");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the timed-out workspace directory was removed: %s",
				 [name UTF8String] ?: "(nil)");
	}
}

// Hosted Linux runs export TMPDIR as the isolated scratch root without TMP or
// TEMP; GNUstep's NSTemporaryDirectory() ignores TMPDIR and would use
// /tmp/GNUstepSecure<uid>, which MADPrivateStorage does not accept as a managed
// root.  The executor workspace must come from the MADURLFactory location
// policy, the same resolver MADPrivateStorage validates against.
static void testExecutorWorkspaceFollowsLocationPolicyWhenTMPDIRDiffersFromGNUstepTemp(void) {
#if defined(__linux__)
	[MADQLTestWorkspaceObserver install];
	const char *oldValue = getenv("TMPDIR");
	char *saved = oldValue != NULL ? strdup(oldValue) : NULL;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *policyRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"madql-location-policy-%@", NSUUID.UUID.UUIDString]];
	BOOL created = [fileManager createDirectoryAtPath: policyRoot
						  withIntermediateDirectories: NO
										   attributes: @{ NSFilePosixPermissions: @(0700) }
												error: NULL];
	if (created) {
		[fileManager setAttributes: @{ NSFilePosixPermissions: @(0700) }
					   ofItemAtPath: policyRoot error: NULL];
	}
	MAD_PASS(created, "the isolated TMPDIR root is created");
	if (created) {
		NSSet<NSString *> *before = MADQLTemporaryEntryNames();
		setenv("TMPDIR", policyRoot.fileSystemRepresentation, 1);
		MAD_PASS_EQUAL([MADURLFactory newURLLocalTemporaryDirectory].path.stringByStandardizingPath,
					   policyRoot.stringByStandardizingPath,
					   "MADURLFactory honors the revised TMPDIR");
		MAD_PASS(![[NSTemporaryDirectory() stringByStandardizingPath] isEqualToString:
				   policyRoot.stringByStandardizingPath],
				 "GNUstep's cached temporary directory differs from the policy root");

		NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
		MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
		provider.urls = urls;
		BOOL gotResult = NO;
		BOOL gotNoError = NO;
		NSUInteger gotRows = 0;
		NSString *errorSummary = nil;
		// The result owns its detached workspace until released, so let the
		// pool drain before checking that the workspace directory is gone.
		@autoreleasepool {
			NSError *error = nil;
			MADQueryResult *result = MADQLExecuteProgramText(
				@"SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o "
				@"ORDER BY o.AccountId DESC, o.OrderCode ASC;",
				urls, provider, nil, &error);
			gotResult = result != nil;
			gotNoError = error == nil;
			gotRows = result.rowCount;
			if (error != nil) errorSummary = [[error description] copy];
		}
		MAD_PASS(gotResult, "the executor creates its workspace under the TMPDIR policy root: %s",
				 [errorSummary UTF8String] ?: "(no error)");
		MAD_PASS(gotNoError, "the executor leaves no error for the policy-root workspace");
		MAD_PASS(gotRows == 5, "the query returns all five rows from the policy-root workspace");
		NSArray<NSString *> *leftovers = [fileManager contentsOfDirectoryAtPath: policyRoot error: NULL];
		MAD_PASS(leftovers.count == 0, "the workspace under the policy root is removed after execution");
		for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
			MAD_PASS(![name hasPrefix: @"mad-run-"],
					 "no executor workspace is left in GNUstep's temporary directory: %s",
					 [name UTF8String] ?: "(nil)");
		}
		[errorSummary release];
		if (saved != NULL) setenv("TMPDIR", saved, 1);
		else unsetenv("TMPDIR");
		free(saved);
		[fileManager removeItemAtPath: policyRoot error: NULL];
	}
#else
	MAD_SKIP(YES, "Linux TMPDIR versus GNUstep NSTemporaryDirectory split");
#endif
}

static void testWorkspaceOwnershipObservationNegativeControl(void) {
	[MADQLTestWorkspaceObserver install];
#if !defined(__APPLE__)
	MAD_PASS([NSTemporaryDirectory() rangeOfString: @"mad-madql-tests-"].location != NSNotFound,
			 "the GNUstep test process uses its private temporary directory");
#endif
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *name = [NSString stringWithFormat: @"mad-run-%@", NSUUID.UUID.UUIDString];
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent: name];
	NSUInteger mark = [MADQLTestWorkspaceObserver mark];
	MAD_PASS([fileManager createDirectoryAtPath: path withIntermediateDirectories: NO attributes: nil error: NULL],
			 "the negative-control workspace directory is created");
	NSArray<NSString *> *created = [MADQLTestWorkspaceObserver createdPathsSinceMark: mark];
	MAD_PASS([created containsObject: path], "the observer records workspace creation for this thread");
	MAD_PASS(!MADQLWorkspacePathsAllRemoved(created, NULL),
			 "negative control: a retained workspace is detected as a leak");
	MAD_PASS([fileManager removeItemAtPath: path error: NULL], "the negative-control workspace directory is removed");
	MAD_PASS(MADQLWorkspacePathsAllRemoved(created, NULL), "removing the workspace clears the leak detection");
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

static void testWorkspaceOwnershipIsolatesRepeatedConcurrentExecutions(void) {
	NSArray<NSString *> *failures = MADQLWorkspaceConcurrentRunRounds();
	MAD_PASS(failures.count == 0, "repeated concurrent workspace ownership failures: %s",
			 [[failures description] UTF8String] ?: "(none)");
}

static void testExecutorMaterializedSourceCacheBoundary(void) {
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
	MAD_PASS(bound.succeeded, "the fixture binds for execution: %s",
			 [[bound.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																 bindings: bindings
																 provider: provider
																  options: nil];
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSSet<NSString *> *beforeTemp = MADQLUnownedTemporaryEntryNames();
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	MAD_PASS(result != nil, "the nested program completes after the refusal is enabled: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the nested program leaves no error");
	MAD_PASS(MADQLTestExecuteSQLCalls == 2, "the parent issues no further source reads");
	MAD_PASS(MADQLTestRefuseExecuteSQL, "the driver refused every further source read");
	MAD_PASS(provider.connectionCalls == 2, "the two-leaf program opens two connections");
	MAD_PASS(result.rowCount == 15, "the nested program returns all 15 rows");
	MADQLExpectObjectsEqual(MADQLColumnKeys(result),
							(@[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ]),
							"the nested program projects its seven columns");
	MADQLExpectObjectsEqual(MADQLSortedRowStrings(result), MADQLExpectedNestedRowsSorted(),
							"the nested program returns the exact expected rows");
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	NSSet<NSString *> *afterTemp = MADQLUnownedTemporaryEntryNames();

	NSArray<MADQLExecutionRecord *> *trace = executor.executionTrace;
	MAD_PASS(trace.count == 3, "the trace has one record per node");
	NSUInteger sourceReadsTotal = 0;
	for (MADQLExecutionRecord *record in trace) {
		MAD_PASS(record.executed, "the trace record is marked executed");
		if ([record.nodeID isEqualToString: bound.rootNodeID]) {
			MAD_PASS(record.nodeKind == MADQLBoundNodeKindLocal, "the root record is local");
			MAD_PASS(record.sourceReads == 0, "the local root issues zero source reads");
			MAD_PASS(record.rowsMaterialized == 15, "the local root materializes 15 rows");
		} else {
			MAD_PASS(record.nodeKind != MADQLBoundNodeKindLocal, "a child record is not local");
			MAD_PASS(record.sourceReads == 1, "a child record issues one source read");
			MAD_PASS(record.rowsMaterialized > 0, "a child record materializes rows");
			sourceReadsTotal += record.sourceReads;
		}
	}
	MAD_PASS(sourceReadsTotal == 2, "the two leaves account for both source reads");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the workspace directory was removed: %s",
				 [name UTF8String] ?: "(nil)");
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(beforeTemp, afterTemp)) {
		NSString *extension = [[name pathExtension] lowercaseString];
		BOOL published = [extension isEqualToString: @"maddb"] ||
						 [extension isEqualToString: @"mdcache"] ||
						 [extension isEqualToString: @"mad"];
		MAD_PASS(!published, "the standalone MADQL run published no cache file: %s",
				 [name UTF8String] ?: "(nil)");
	}

	MADQLTestExecuteSQLCalls = 0;
	MADQLTestProvider *refusalProvider = [[MADQLTestProvider alloc] init];
	refusalProvider.urls = urls;
	refusalProvider.countingConnections = YES;
	error = nil;
	MADQueryResult *refused = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, refusalProvider, nil, &error);
	MAD_PASS(refused == nil, "a later source read is refused");
	MAD_PASS(error != nil, "the refused source read reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the refusal uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorSource, "the refusal is a source error");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_SOURCE",
				   "the refusal diagnostic code is E_SOURCE");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLSourceNameErrorKey], @"alpha",
				   "the refusal names the source");
	MAD_PASS([error.userInfo objectForKey: MADQLQuerySymbolErrorKey] != nil,
			 "the refusal names the node");
	MAD_PASS([error.localizedDescription rangeOfString: @"refused a source read"].location != NSNotFound,
			 "the refusal preserves the driver detail");
	MAD_PASS(MADQLTestExecuteSQLCalls == 1, "the refused read was attempted once");
	MAD_PASS(refusalProvider.connectionCalls == 1, "the refused read opened one connection");

	MADQLTestProvider *connectRefusal = [[MADQLTestProvider alloc] init];
	connectRefusal.urls = urls;
	connectRefusal.refuseConnections = YES;
	error = nil;
	MADQueryResult *connectRefused = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o;",
		urls, connectRefusal, nil, &error);
	MAD_PASS(connectRefused == nil, "a provider connection refusal fails execution");
	MAD_PASS(error != nil, "the connection refusal reports an error");
	MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the connection refusal uses MADQLErrorDomain");
	MAD_PASS(error.code == MADQLErrorSource, "the connection refusal is a source error");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_SOURCE",
				   "the connection refusal diagnostic code is E_SOURCE");
	MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLSourceNameErrorKey], @"alpha",
				   "the connection refusal names the source");
	MAD_PASS([error.localizedDescription rangeOfString: @"connection refusal"].location != NSNotFound,
			 "the connection refusal preserves the provider detail");
	MAD_PASS(connectRefusal.connectionCalls == 1, "the connection provider was called once");

	MADQLTestRefuseAfterExecuteSQLCalls = 0;
	MADQLTestRefuseExecuteSQL = NO;
	MADQLTestExecuteSQLCalls = 0;
}

static void testExecutorWithSharedNodeExecutesOnce(void) {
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
	MAD_PASS(sharedBound.succeeded, "the shared-node program binds: %s",
			 [[sharedBound.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MADQLExecutor *sharedExecutor = [[MADQLExecutor alloc] initWithBoundStatement: sharedBound
																		bindings: bindings
																		provider: sharedProvider
																		 options: nil];
	NSError *error = nil;
	MADQueryResult *sharedResult = [sharedExecutor executeWithError: &error];
	MAD_PASS(sharedResult != nil, "the shared-node program executes: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the shared-node program leaves no error");
	MADQLExpectObjectsEqual(MADQLColumnKeys(sharedResult), (@[ @"LeftCode", @"RightCode" ]),
							"the shared-node program projects two columns");
	MAD_PASS(sharedResult.rowCount == 7, "the shared-node program returns seven rows");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(sharedResult), expectedRows,
							"the shared-node program returns the self-join rows");
	MAD_PASS(sharedProvider.connectionCalls == 1, "the shared node opens one source connection");
	NSArray<MADQLExecutionRecord *> *sharedTrace = sharedExecutor.executionTrace;
	MAD_PASS(sharedTrace.count == 2, "the trace has one shared source node plus the local root");
	MADQLExecutionRecord *sharedSource = nil;
	NSUInteger sharedSourceReads = 0;
	for (MADQLExecutionRecord *record in sharedTrace) {
		if (record.nodeKind == MADQLBoundNodeKindLocal) continue;
		sharedSource = record;
		sharedSourceReads += record.sourceReads;
	}
	MAD_PASS(sharedSource != nil, "the trace records the shared source node");
	MAD_PASS(sharedSourceReads == 1, "the shared source node is read once");
	MAD_PASS(sharedSource.sourceReads == 1, "the shared source record issues one read");
	MAD_PASS(sharedSource.rowsMaterialized == 5, "the shared source materializes five rows");
	MAD_PASS([sharedSource.nodeName caseInsensitiveCompare: @"Shared"] == NSOrderedSame,
			 "the source node is Shared: %s", [sharedSource.nodeName UTF8String] ?: "(nil)");
	MADQLExecutionRecord *sharedRootRecord = sharedTrace.lastObject;
	MAD_PASS(sharedRootRecord.nodeKind == MADQLBoundNodeKindLocal, "the shared root record is local");
	MAD_PASS(sharedRootRecord.sourceReads == 0, "the shared local root issues zero source reads");
	MAD_PASS(sharedRootRecord.rowsMaterialized == 7, "the shared local root materializes seven rows");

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
	MAD_PASS(separateBound.succeeded, "the separate-derived program binds: %s",
			 [[separateBound.diagnostics description] UTF8String] ?: "(no diagnostics)");
	MADQLExecutor *separateExecutor = [[MADQLExecutor alloc] initWithBoundStatement: separateBound
																		  bindings: bindings
																		  provider: separateProvider
																		   options: nil];
	error = nil;
	MADQueryResult *separateResult = [separateExecutor executeWithError: &error];
	MAD_PASS(separateResult != nil, "the separate-derived program executes: %s",
			 [[error description] UTF8String] ?: "(no error)");
	MAD_PASS(error == nil, "the separate-derived program leaves no error");
	MAD_PASS(separateResult.rowCount == 7, "the separate-derived program returns seven rows");
	MADQLExpectObjectsEqual(MADQLRowStringsInOrder(separateResult), expectedRows,
							"the separately spelled subqueries return the same rows");
	NSArray<MADQLExecutionRecord *> *separateTrace = separateExecutor.executionTrace;
	MAD_PASS(separateTrace.count == 3, "the trace has two source nodes plus the local root");
	NSUInteger separateSourceNodes = 0;
	NSUInteger separateSourceReads = 0;
	for (MADQLExecutionRecord *record in separateTrace) {
		if (record.nodeKind == MADQLBoundNodeKindLocal) continue;
		separateSourceNodes++;
		separateSourceReads += record.sourceReads;
		MAD_PASS(record.sourceReads == 1, "each separately spelled subquery issues one read");
		MAD_PASS(record.rowsMaterialized == 5, "each separately spelled subquery materializes five rows");
	}
	MAD_PASS(separateSourceNodes == 2, "the separately spelled subqueries are two source nodes");
	MAD_PASS(separateSourceReads == 2, "the separately spelled subqueries read twice");
	MADQLExecutionRecord *separateRootRecord = separateTrace.lastObject;
	MAD_PASS(separateRootRecord.nodeKind == MADQLBoundNodeKindLocal, "the separate local root is last");
	MAD_PASS(separateRootRecord.sourceReads == 0, "the separate local root issues zero source reads");
	MAD_PASS(separateRootRecord.rowsMaterialized == 7, "the separate local root materializes seven rows");
}

static void testQueryStringAtScaleRoundsBinaryArtifacts(void) {
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1158.3799999999999", 2), @"1158.38",
				   "excess binary fraction digits round to the declared scale");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"-1158.3799999999999", 2), @"-1158.38",
				   "negative excess fraction digits round to the declared scale");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1079.19", 2), @"1079.19",
				   "an exact scale-2 value is unchanged");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"40", 2), @"40.00", "integer values are padded");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1234.5", 2), @"1234.50", "shorter fractions are padded");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1E-3", 2), @"0.00", "small exponent values round to scale");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"12345678901234567890123456789012345678.999", 2),
				   @"12345678901234567890123456789012345679.00",
				   "values past 38 digits round exactly");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"123456789012345678901234567890123456789.567", 2),
				   @"123456789012345678901234567890123456789.57",
				   "39-digit values keep their exact integer digits");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1e10", 2), @"10000000000.00", "positive exponents expand");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1.234e-127", 2), @"0.00", "tiny negative exponents round to zero");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1e-128", 2), @"0.00", "very small exponents round to zero");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"-0.004", 2), @"0.00", "negative zero is normalized");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"-0.005", 2), @"-0.01", "negative half rounds away from zero");
	NSMutableString *huge = [NSMutableString stringWithString:@"1"];
	for (int i = 0; i < 128; i++) [huge appendString:@"0"];
	[huge appendString:@".00"];
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"1e128", 2), huge, "1e128 expands to the declared scale");
	MAD_PASS_EQUAL(MADQueryStringAtScale(@"not-a-number", 2), @"not-a-number",
				   "non-numeric text is returned unchanged");
}

static void testSourceParameterValuesAreRedactedFromDriverErrors(void) {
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
	MAD_PASS(result == nil, "a driver error fails the query");
	MAD_NEED(error != nil, @"the driver error is reported");
	if (error != nil) {
		MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the driver error uses MADQLErrorDomain");
		MAD_PASS(error.code == MADQLErrorSource, "the driver error is a source error");
		MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_SOURCE",
					   "the driver error diagnostic code is E_SOURCE");
		MAD_PASS([error.localizedDescription rangeOfString: @"rejected the statement"].location != NSNotFound,
				 "the driver detail is preserved");
		MAD_PASS([error.localizedDescription rangeOfString: @"secret-value"].location == NSNotFound,
				 "the bound parameter value is redacted from the error");
		MAD_PASS([error.localizedDescription rangeOfString: @"'secret-value'"].location == NSNotFound,
				 "the quoted bound parameter value is redacted from the error");
		NSError *underlying = [error.userInfo objectForKey: NSUnderlyingErrorKey];
		if (underlying != nil) {
			MAD_PASS([underlying.localizedDescription rangeOfString: @"secret-value"].location == NSNotFound,
					 "the underlying error does not carry the bound parameter value");
		}
	}
	MADQLTestExecuteSQLCalls = 0;
}

static void testTextParameterRejectsInvalidUTF8(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	unichar lone = 0xD800;
	NSString *invalid = [NSString stringWithCharacters: &lone length: 1];
	MAD_NEED(invalid != nil, @"GNUstep NSString cannot construct an unpaired surrogate; invalid UTF-8 TEXT rejection is covered on Apple");
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	options.parameterValues = @{ @"p": invalid };
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"PARAMETER p TEXT; SELECT o.OrderCode AS OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = :p;",
		urls, provider, options, &error);
	MAD_PASS(result == nil, "an invalid UTF-8 TEXT parameter is refused");
	MAD_NEED(error != nil, @"the invalid TEXT parameter reports an error");
	if (error != nil) {
		MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_TYPE",
					   "the invalid TEXT parameter uses E_TYPE");
		MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLReasonErrorKey], @"type_mismatch",
					   "the invalid TEXT parameter reason is type_mismatch");
	}
	MAD_PASS(provider.connectionCalls == 0, "invalid parameter validation precedes source connections");
}


static void testExecutorDiskBackedResultRowsPagingAndCleanup(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(3000, @"big-disk-result.sqlite3");
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSString *query = @"SELECT a.id AS id, a.label AS label FROM big.Big AS a ORDER BY a.id ASC;";
	NSError *error = nil;
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSUInteger workspaceMark = [MADQLTestWorkspaceObserver mark];
	@autoreleasepool {
		MADQueryResult *result = MADQLExecuteProgramText(query, urls, provider, nil, &error);
		MAD_PASS(result != nil, "the disk-backed result query completes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		MAD_PASS(error == nil, "the disk-backed result query leaves no error");
		MAD_PASS(result.rowCount == 3000, "the disk-backed result reports 3000 rows");
		MAD_PASS(result.returned == 3000, "the disk-backed result returns 3000 rows");
		MAD_PASS(!result.truncated, "the full disk-backed result is not truncated");
		NSArray<NSString *> *ownedWorkspaces = [MADQLTestWorkspaceObserver createdPathsSinceMark: workspaceMark];
		BOOL ownsWorkspace = ownedWorkspaces.count > 0;
		for (NSString *path in ownedWorkspaces) {
			if (![[NSFileManager defaultManager] fileExistsAtPath: path]) ownsWorkspace = NO;
		}
		MAD_PASS(ownsWorkspace, "a live result owns its private workspace");
		NSUInteger indexes[] = { 2999, 0, 1500, 1, 2998, 42, 1234 };
		for (NSUInteger i = 0; i < sizeof(indexes) / sizeof(indexes[0]); i++) {
			NSUInteger index = indexes[i];
			NSArray *row = [result rowAtIndex: index];
			MAD_PASS(row != nil, "random row %lu is readable", (unsigned long)index);
			MAD_PASS(row.count == 2, "random row %lu has two columns", (unsigned long)index);
			MAD_PASS_EQUAL(row[0], @(index + 1), "random row id matches");
			NSString *expectedLabel = [NSString stringWithFormat: @"row-%lu", (unsigned long)(index + 1)];
			MAD_PASS_EQUAL(row[1], expectedLabel, "random row label matches");
		}
		MAD_PASS([result rowAtIndex: 3000] == nil, "an out-of-range row is nil");
		MAD_PASS_EQUAL([[result rowAtIndex: 5] objectAtIndex: 1], @"row-6", "sequential row after random access is correct");
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "releasing the result removes its workspace: %s",
				 [name UTF8String] ?: "(nil)");
	}

	MADQLExecutionOptions *paging = [[MADQLExecutionOptions alloc] init];
	paging.selectedColumnKeys = @[ @"label" ];
	paging.pageOffset = 1000;
	paging.pageLimit = 250;
	error = nil;
	NSSet<NSString *> *beforePaging = MADQLTemporaryEntryNames();
	@autoreleasepool {
		MADQueryResult *page = MADQLExecuteProgramText(query, urls, provider, paging, &error);
		MAD_PASS(page != nil, "the paged result query completes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		MAD_PASS(error == nil, "the paged result query leaves no error");
		MAD_PASS(page.rowCount == 3000, "the paged result keeps the total row count");
		MAD_PASS(page.returned == 250, "the paged result returns the page row count");
		MAD_PASS(page.truncated, "the paged result is marked truncated");
		MAD_PASS_EQUAL(MADQLColumnKeys(page), (@[ @"label" ]), "the paged result projects the selected column");
		MAD_PASS_EQUAL([page rowAtIndex: 0][0], @"row-1001", "the page first row is correct");
		MAD_PASS_EQUAL([page rowAtIndex: 125][0], @"row-1126", "the page middle row is correct");
		MAD_PASS_EQUAL([page rowAtIndex: 249][0], @"row-1250", "the page last row is correct");
		MAD_PASS([page rowAtIndex: 250] == nil, "the page index past the page is nil");
		MAD_PASS(page.rows.count == 250, "materializing the page keeps its row count");
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(beforePaging, MADQLTemporaryEntryNames())) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "releasing a paged result removes its workspace: %s",
				 [name UTF8String] ?: "(nil)");
	}

	MADQLExecutionOptions *tailOptions = [[MADQLExecutionOptions alloc] init];
	tailOptions.pageOffset = 2990;
	tailOptions.pageLimit = 20;
	error = nil;
	@autoreleasepool {
		MADQueryResult *tail = MADQLExecuteProgramText(query, urls, provider, tailOptions, &error);
		MAD_PASS(tail != nil, "the tail paged result query completes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		MAD_PASS(error == nil, "the tail paged result query leaves no error");
		MAD_PASS(tail.rowCount == 3000, "the tail page keeps the total row count");
		MAD_PASS(tail.returned == 10, "the tail page returns the remaining rows");
		MAD_PASS(tail.truncated, "the tail page is marked truncated");
		MAD_PASS_EQUAL([tail rowAtIndex: 0][0], @2991, "the tail page starts at row 2991");
		MAD_PASS_EQUAL([tail rowAtIndex: 9][0], @3000, "the tail page ends at row 3000");
		MAD_PASS([tail rowAtIndex: 10] == nil, "the tail page has no row past its end");
	}

	before = MADQLTemporaryEntryNames();
	@autoreleasepool {
		MADQueryResult *rowsResult = MADQLExecuteProgramText(query, urls, provider, nil, &error);
		MAD_PASS(rowsResult != nil, "the materialized rows query completes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		NSArray<NSArray *> *rows = rowsResult.rows;
		MAD_PASS(rows.count == 3000, "the materialized rows array has 3000 rows");
		MAD_PASS_EQUAL(rows[2999][1], @"row-3000", "the last materialized row is correct");
		for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
			MAD_PASS(![name hasPrefix: @"mad-run-"], "materializing rows releases the workspace: %s",
					 [name UTF8String] ?: "(nil)");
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
		MAD_PASS(types != nil, "the typed disk-backed query completes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		MAD_PASS(error == nil, "the typed disk-backed query leaves no error");
		MAD_PASS(types.rowCount == 2, "the typed disk-backed result has two rows");
		MAD_PASS(types.columns[1].kind == MADQueryValueKindNumber, "the numeric column keeps its kind");
		MAD_PASS(types.columns[1].scale == 2, "the numeric column keeps its scale");
		MAD_PASS(types.columns[3].kind == MADQueryValueKindBinary, "the blob column keeps its kind");
		NSArray *first = [types rowAtIndex: 0];
		NSArray *second = [types rowAtIndex: 1];
		const uint8_t bytes[] = { 0x00, 0x01, 0xFE };
		MAD_PASS_EQUAL(first[0], @1, "the first integer value survives the workspace round trip");
		MAD_PASS_EQUAL(first[1], @"12.50", "the scaled decimal value survives the workspace round trip");
		MAD_PASS_EQUAL(first[2], @"café", "the UTF-8 text value survives the workspace round trip");
		NSData *expectedPayload = [NSData dataWithBytes: bytes length: sizeof(bytes)];
		MAD_PASS_EQUAL(first[3], expectedPayload, "the binary value survives the workspace round trip");
		MAD_PASS_EQUAL(second[0], @2, "the second integer value survives the workspace round trip");
		MAD_PASS_EQUAL(second[1], [NSNull null], "NULL survives the workspace round trip");
		MAD_PASS_EQUAL(second[2], @"", "the empty text value survives the workspace round trip");
		MAD_PASS_EQUAL(second[3], [NSData data], "the empty binary value survives the workspace round trip");
	}
}

static void testExecutorResultWorkspaceBudgetAndCleanup(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(100, @"big-budget-result.sqlite3");
	NSString *query = @"SELECT a.id AS id, a.label AS label FROM big.Big AS a ORDER BY a.id ASC;";
	MADQLStatement *statement = MADQLParseExpectSuccess(query);
	MAD_NEED(statement != nil, @"the budget query parses");
	if (statement == nil) return;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	MAD_NEED(bound.succeeded, @"the budget query binds");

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
		MAD_PASS(result != nil, "the workspace probe completes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		MAD_PASS(error == nil, "the workspace probe leaves no error");
		MAD_PASS(result.rowCount == 100, "the workspace probe returns 100 rows");
		MAD_PASS_EQUAL([[result rowAtIndex: 0] objectAtIndex: 0], @1, "the workspace probe row is readable");
		peak = [probe testingPeakWorkspaceBytes];
	}
	MADQL_TEST_RELEASE(probe);
	MAD_PASS(peak > 0, "the root result table is counted in the temporary workspace");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "releasing the result removes its workspace: %s",
				 [name UTF8String] ?: "(nil)");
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
		MAD_PASS(exactResult != nil, "the exact temporary workspace limit passes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		MAD_PASS(error == nil, "the exact temporary workspace limit leaves no error");
		MAD_PASS(exactResult.rowCount == 100, "the exact-limit result returns 100 rows");
		MAD_PASS_EQUAL([[exactResult rowAtIndex: 99] objectAtIndex: 1], @"row-100",
					   "the exact-limit last row is correct");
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
		MAD_PASS(overResult == nil, "one byte below the root result workspace peak is refused");
		MAD_PASS(error != nil, "the refused temporary workspace reports an error");
		if (error != nil) {
			MAD_PASS_EQUAL(error.domain, MADQLErrorDomain, "the refused workspace uses MADQLErrorDomain");
			MAD_PASS(error.code == MADQLErrorLimit, "the refused workspace is MADQLErrorLimit");
			MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLDiagnosticCodeErrorKey], @"E_LIMIT",
						   "the refused workspace diagnostic code is E_LIMIT");
			MAD_PASS_EQUAL([error.userInfo objectForKey: MADQLReasonErrorKey], @"budget_exceeded",
						   "the refused workspace reason is budget_exceeded");
		}
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(beforeOver, MADQLTemporaryEntryNames())) {
		MAD_PASS(![name hasPrefix: @"mad-run-"], "the refused execution removes its workspace: %s",
				 [name UTF8String] ?: "(nil)");
	}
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

static void testSourceOrderLoweringAcrossDrivers(void) {
	MADQLRunSourceOrderLoweringChecks();
}

static void testStage3DParserPrinterAndBinder(void) {
	MADQL3DRunParserPrinterChecks();
}

static void testStage3DAcceptanceAAndPlanning(void) {
	MADQL3DRunAcceptanceAAndPlanningChecks();
}

static void testStage3DSetOperationsExpressionsAndAggregates(void) {
	MADQL3DRunSetOperationAndExpressionChecks();
}

MAD_TEST_MAIN("MADQLTests",
	MAD_TEST(testParserAndIdentifierHelpers),
	MAD_TEST(testParserGrammarFeatures),
	MAD_TEST(testParserDiagnostics),
	MAD_TEST(testParserSpansAndQuotedNames),
	MAD_TEST(testCanonicalPrinter),
	MAD_TEST(testCanonicalUnaliasedSourceQualifiedReferencesBind),
	MAD_TEST(testBinderFixtureOrderAndIdentity),
	MAD_TEST(testBinderScopeAndConditions),
	MAD_TEST(testBinderWithAndParameterErrors),
	MAD_TEST(testBinderCatalogValidation),
	MAD_TEST(testPlanShapeWithoutConnecting),
	MAD_TEST(testExecutorSingleSourceAndNullPlacement),
	MAD_TEST(testSourceOrderLoweringAcrossDrivers),
	MAD_TEST(testExecutorNestedFixture),
	MAD_TEST(testExecutorChildQueriesAndEmptyChild),
	MAD_TEST(testExecutorThirdNestingLevel),
	MAD_TEST(testExecutorBoundaryTraceAndPositiveControl),
	MAD_TEST(testExecutorLimits),
	MAD_TEST(testExecutorBudgetsPerNodeAndStreaming),
	MAD_TEST(testExecutorTypedParameters),
	MAD_TEST(testExecutorGroupByQuotedAndPaging),
	MAD_TEST(testExecutorBlockingLocalQueryCancellationAndTimeout),
	MAD_TEST(testExecutorSourceQueryCancellationDuringSQLiteStep),
	MAD_TEST(testExecutorLocalTimeoutDetectsIneffectiveInterrupt),
	MAD_TEST(testExecutorTimeoutDeadlineIncludesPreparation),
	MAD_TEST(testExecutorMaterializedSourceCacheBoundary),
	MAD_TEST(testExecutorWorkspaceFollowsLocationPolicyWhenTMPDIRDiffersFromGNUstepTemp),
	MAD_TEST(testWorkspaceOwnershipObservationNegativeControl),
	MAD_TEST(testWorkspaceOwnershipIsolatesRepeatedConcurrentExecutions),
	MAD_TEST(testExecutorWithSharedNodeExecutesOnce),
	MAD_TEST(testSourceParameterValuesAreRedactedFromDriverErrors),
	MAD_TEST(testTextParameterRejectsInvalidUTF8),
	MAD_TEST(testQueryStringAtScaleRoundsBinaryArtifacts),
	MAD_TEST(testExecutorDiskBackedResultRowsPagingAndCleanup),
	MAD_TEST(testExecutorResultWorkspaceBudgetAndCleanup),
	MAD_TEST(testStage3DParserPrinterAndBinder),
	MAD_TEST(testStage3DAcceptanceAAndPlanning),
	MAD_TEST(testStage3DSetOperationsExpressionsAndAggregates),
	MAD_TEST(testBug070CancellationOptionsSynchronization),
	MAD_TEST(testBug070ConcurrentCancellationIsolation),
	MAD_TEST(testBug072ProbeCancellerSynchronizedCompletion),
	MAD_TEST(testBug069SequentialHeterogeneousReuseAndImmutability),
	MAD_TEST(testBug069CompoundAndComposedRuntimeResolution),
	MAD_TEST(testBug069ConcurrentSharedStatementIsolation));
