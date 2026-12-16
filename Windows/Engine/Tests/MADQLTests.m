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

#import <sqlite3.h>
#include <time.h>
#if defined(_WIN32)
#include <windows.h>
#undef small
#undef large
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

#if !__has_feature(objc_arc)
#define MADQL_TEST_RELEASE(object) do { [(object) release]; (object) = nil; } while (0)
#else
#define MADQL_TEST_RELEASE(object) do { (object) = nil; } while (0)
#endif

#pragma mark - Test doubles
@interface MADQLExecutor (MADQLTestsFaultInjection)
- (void)setTestingSuppressLocalInterrupt:(BOOL)suppress;
- (void)setTestingLocalSQLWillStepBlock:(void (^)(void))block;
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

@interface MADQLTestProbeCanceller : NSObject
@property (nonatomic, strong) MADQLExecutionOptions *options;
@property (nonatomic) BOOL observedOperation;
@property (nonatomic) NSTimeInterval cancelRequestedAt;
@property (nonatomic) BOOL completed;
- (void)run:(id)__unused unused;
@end

@implementation MADQLTestProbeCanceller

- (void)run:(id)__unused unused {
	NSCondition *condition = MADQLTestProbeCondition;
	if (condition == nil) return;
	[condition lock];
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: 10.0];
	while (!MADQLTestProbeEntered) {
		if (![condition waitUntilDate: limit]) break;
	}
	BOOL entered = MADQLTestProbeEntered;
	[condition unlock];
	self.observedOperation = entered;
	if (!entered) return;
	self.cancelRequestedAt = MADQLTestMonotonicTime();
	[self.options cancel];
	[NSThread sleepForTimeInterval: 0.03];
	MADQLTestProbeRelease();
	self.completed = YES;
}

@end

@interface MADQLTestProvider : NSObject <MADQLSourceConnectionProvider>
@property (nonatomic, strong) NSDictionary<NSString *, NSURL *> *urls;
@property (nonatomic) NSUInteger connectionCalls;
@property (nonatomic) NSUInteger maximumConnectionCalls;
@property (nonatomic) BOOL countingConnections;
@property (nonatomic) BOOL refuseConnections;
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

static NSSet<NSString *> *MADQLTemporaryEntryNames(void) {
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

	MADQLExecutionOptions *timeoutOptions = [[MADQLExecutionOptions alloc] init];
	timeoutOptions.timeout = 0.5;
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
		NSTimeInterval target = MADQLTestMonotonicTime() + 0.55;
		while (MADQLTestMonotonicTime() < target) {
			[NSThread sleepForTimeInterval: 0.002];
		}
		timeoutHookReturnedAt = MADQLTestMonotonicTime();
	}];
	before = MADQLTemporaryEntryNames();
	error = nil;
	MADQueryResult *timedOut = [timeoutExecutor executeWithError: &error];
	NSTimeInterval timeoutAfterHook = enteredTimeoutStep ? MADQLTestMonotonicTime() - timeoutHookReturnedAt : 1000.0;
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
	NSTimeInterval waitLimit = MADQLTestMonotonicTime() + 2.0;
	while (!canceller.completed && MADQLTestMonotonicTime() < waitLimit) {
		[NSThread sleepForTimeInterval: 0.001];
	}
	MAD_PASS(MADQLTestProbeIsEntered(), "the test SQLite function ran inside sqlite3_step");
	MAD_PASS(canceller.observedOperation, "the cancellation was requested during SQLite execution");
	MAD_PASS(canceller.completed, "the probe canceller completed");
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

	MADQLExecutionOptions *timeoutOptions = [[MADQLExecutionOptions alloc] init];
	timeoutOptions.timeout = 0.5;
	MADQLTestProvider *timeoutProvider = [[MADQLTestProvider alloc] init];
	timeoutProvider.urls = urls;
	MADQLExecutor *timeoutExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																			 bindings: bindings
																			 provider: timeoutProvider
																			  options: timeoutOptions];
	__block NSTimeInterval normalHookAt = 0;
	[timeoutExecutor setTestingLocalSQLWillStepBlock: ^{
		NSTimeInterval target = MADQLTestMonotonicTime() + 0.55;
		while (MADQLTestMonotonicTime() < target) {
			[NSThread sleepForTimeInterval: 0.002];
		}
		normalHookAt = MADQLTestMonotonicTime();
	}];
	NSError *error = nil;
	MADQueryResult *normalTimeout = [timeoutExecutor executeWithError: &error];
	NSTimeInterval normalAfterHook = MADQLTestMonotonicTime() - normalHookAt;
	MAD_PASS(normalHookAt > 0, "the normal timeout reached the local sqlite3_step hook");
	MAD_PASS(normalTimeout == nil, "the normal timeout returns no result");
	MAD_PASS(error != nil && error.code == MADQLErrorTimeout, "the normal timeout reports E_TIMEOUT");

	MADQLExecutionOptions *suppressedOptions = [[MADQLExecutionOptions alloc] init];
	suppressedOptions.timeout = 0.5;
	MADQLTestProvider *suppressedProvider = [[MADQLTestProvider alloc] init];
	suppressedProvider.urls = urls;
	MADQLExecutor *suppressedExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																				 bindings: bindings
																				 provider: suppressedProvider
																				  options: suppressedOptions];
	[suppressedExecutor setTestingSuppressLocalInterrupt: YES];
	__block NSTimeInterval suppressedHookAt = 0;
	[suppressedExecutor setTestingLocalSQLWillStepBlock: ^{
		NSTimeInterval target = MADQLTestMonotonicTime() + 0.55;
		while (MADQLTestMonotonicTime() < target) {
			[NSThread sleepForTimeInterval: 0.002];
		}
		suppressedHookAt = MADQLTestMonotonicTime();
	}];
	error = nil;
	MADQueryResult *suppressedTimeout = [suppressedExecutor executeWithError: &error];
	NSTimeInterval suppressedAfterHook = MADQLTestMonotonicTime() - suppressedHookAt;
	MAD_PASS(suppressedHookAt > 0, "the positive control timeout reached the local sqlite3_step hook");
	MAD_PASS(suppressedTimeout == nil, "the suppressed timeout returns no result");
	MAD_PASS(error != nil && error.code == MADQLErrorTimeout, "the suppressed timeout reports E_TIMEOUT");
	MAD_PASS(suppressedAfterHook > 0.2, "the positive control runs the full blocking scan without an interrupt");
	MAD_PASS(normalAfterHook < suppressedAfterHook * 0.5,
			 "the bounded-cancellation assertion detects an ineffective interrupt");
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
	@autoreleasepool {
		MADQueryResult *result = MADQLExecuteProgramText(query, urls, provider, nil, &error);
		MAD_PASS(result != nil, "the disk-backed result query completes: %s",
				 [[error description] UTF8String] ?: "(no error)");
		MAD_PASS(error == nil, "the disk-backed result query leaves no error");
		MAD_PASS(result.rowCount == 3000, "the disk-backed result reports 3000 rows");
		MAD_PASS(result.returned == 3000, "the disk-backed result returns 3000 rows");
		MAD_PASS(!result.truncated, "the full disk-backed result is not truncated");
		BOOL ownsWorkspace = NO;
		for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
			if ([name hasPrefix: @"mad-run-"]) ownsWorkspace = YES;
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
	MAD_TEST(testExecutorMaterializedSourceCacheBoundary),
	MAD_TEST(testExecutorWithSharedNodeExecutesOnce),
	MAD_TEST(testSourceParameterValuesAreRedactedFromDriverErrors),
	MAD_TEST(testTextParameterRejectsInvalidUTF8),
	MAD_TEST(testQueryStringAtScaleRoundsBinaryArtifacts),
	MAD_TEST(testExecutorDiskBackedResultRowsPagingAndCleanup),
	MAD_TEST(testExecutorResultWorkspaceBudgetAndCleanup));
