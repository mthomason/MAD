//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  MADPayrollLabHarness.m
//
//  An in-process driver for the payroll lab's credential, timing, principal and
//  publication checks.  It opens real documents through MADHeadlessDocument, runs
//  one or more MADOperationRefreshComposed operations on an operation queue, and
//  observes the actual database sessions the engine uses.  Observation is installed
//  only in this tool: it wraps the drivers' -executeSQL: entry point to run an
//  identity SELECT on the same connection immediately before the source statement,
//  and it adds deterministic wait points and (optionally) a publication failure.
//  Nothing here is compiled into the engine or the app.
//
//  Secrets are read from a caller-supplied scenario file (mode 0600, outside the
//  repository) and are redacted from every event and result string.  Events never
//  include passwords or SQL bind values.
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADOperationHoldsCredentialsProtocol.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportExporterCSV.h>
#import <MAD/MADReportExporterJSON.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseType.h>

#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADOperationObserver.h>
#import <MADFoundation/MADDataTableVirtual.h>

#import <MADMySQL/MADDatabaseMySQL.h>
#import <MADPostgres/MADDatabasePostgres.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADTdsClient/MADDatabaseSQLServer.h>
#import <MADTds/sybdb.h>

#import "MADCLIParser.h"

// The process wrapper is not in the public umbrella header; declaring the one
// accessor used here lets the harness read the DBPROCESS it already opened.
@interface MADDatabaseProcessSQLServer : NSObject
- (void *)process NS_RETURNS_INNER_POINTER;
@end

// The plan object is internal to MADOperationRefreshComposed; the harness only
// reads its identifier and name through KVC.
@interface MADOperationRefreshComposed (PayrollLabHarness)
- (nullable MADDataResult *)refreshLeafNode:(id)plan
								credentials:(nullable MADCredential *)credentials
							 cacheDirectory:(NSURL *)cacheDirectory;
@end

#pragma mark - Redaction and small helpers

static NSMutableArray<NSString *> *PSSensitiveTokens(void) {
	static NSMutableArray<NSString *> *tokens;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		tokens = [NSMutableArray array];
	});
	return tokens;
}

static NSString *PSSanitizeString(NSString *input) {
	if (input == nil) return nil;
	NSString *result = [input copy];
	@synchronized (PSSensitiveTokens()) {
		for (NSString *token in PSSensitiveTokens()) {
			if (token.length == 0) continue;
			result = [result stringByReplacingOccurrencesOfString:token withString:@"<redacted>"];
		}
	}
	return result;
}

static id PSSanitizeJSON(id object) {
	if (object == nil) return [NSNull null];
	if ([object isKindOfClass:[NSString class]]) return PSSanitizeString(object);
	if ([object isKindOfClass:[NSArray class]]) {
		NSMutableArray *array = [NSMutableArray arrayWithCapacity:[object count]];
		for (id item in object) [array addObject:PSSanitizeJSON(item)];
		return array;
	}
	if ([object isKindOfClass:[NSDictionary class]]) {
		NSMutableDictionary *dictionary = [NSMutableDictionary dictionaryWithCapacity:[object count]];
		for (id key in object) {
			id value = PSSanitizeJSON(object[key]);
			dictionary[[key description]] = value;
		}
		return dictionary;
	}
	return object;
}

static NSString *PSToString(id value) {
	if (value == nil || value == [NSNull null]) return nil;
	if ([value isKindOfClass:[NSString class]]) return value;
	if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
	if ([value isKindOfClass:[NSData class]]) return [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
	return [value description];
}

static NSString *PSNormalizedColumn(NSString *key) {
	NSMutableString *out = [NSMutableString stringWithCapacity:key.length];
	for (NSUInteger i = 0; i < key.length; i++) {
		unichar character = [key characterAtIndex:i];
		if (character >= 'A' && character <= 'Z') character = (unichar)(character + ('a' - 'A'));
		if ((character >= 'a' && character <= 'z') || (character >= '0' && character <= '9')) {
			[out appendFormat:@"%C", character];
		}
	}
	return out;
}

static NSArray<NSString *> *PSDistinctColumns(void) {
	static NSArray<NSString *> *names;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		names = @[ @"regionid", @"regionname", @"periodcode", @"periodname",
				   @"payperiod", @"budgetstate", @"centerid", @"centername",
				   @"costcenterid" ];
	});
	return names;
}

static NSNumber *PSMonotonicNow(void) {
	return @([NSProcessInfo processInfo].systemUptime);
}

static NSError *PSHarnessError(NSString *message) {
	return [NSError errorWithDomain:@"PSHarness" code:1
						   userInfo:@{ NSLocalizedDescriptionKey: message }];
}

#pragma mark - Gates, triggers and per-operation state

@interface PSGate : NSObject
@property (nonatomic, strong) NSDictionary *config;
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, copy) NSString *point;
@property (nonatomic, strong) NSNumber *queryId;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, assign) BOOL fired;
@property (nonatomic, assign) BOOL released;
@property (nonatomic, assign) BOOL cancelIssued;
@property (nonatomic, assign) double holdMilliseconds;
@property (nonatomic, assign) BOOL cancelWhileHeld;
@property (nonatomic, copy) NSString *cancelTargetAlias;
@property (nonatomic, copy) NSString *releaseAfter;
@property (nonatomic, strong) NSDictionary *releaseOnEvent;
@property (nonatomic, copy) NSString *releaseFile;
@property (nonatomic, copy) NSString *signalFile;
@end

@implementation PSGate
@end

@class PSRun;
@class PSOpState;
@class PSFinishObserver;

@interface PSOpState : NSObject
@property (nonatomic, copy) NSString *alias;
@property (nonatomic, copy) NSString *documentAlias;
@property (nonatomic, copy) NSString *kind;                 // composed | ordinary | cli
@property (nonatomic, strong) NSDictionary *configuration;
@property (nonatomic, copy) NSString *afterAlias;
@property (nonatomic, strong) NSDictionary *startOnEvent;
@property (nonatomic, strong) NSDictionary *hold;
@property (nonatomic, strong) NSArray<PSGate *> *gates;
@property (nonatomic, strong) NSDictionary<NSNumber *, MADCredential *> *credentialsByQueryIdentifier;
@property (nonatomic, strong) NSDictionary<NSString *, MADCredential *> *credentialsByConnectionString;
@property (nonatomic, strong) MADCredential *fallbackCredential;
@property (nonatomic, assign) BOOL cancelBeforeStart;
@property (nonatomic, assign) BOOL failPublish;
@property (nonatomic, assign) BOOL failCommit;
@property (nonatomic, assign) BOOL statsEnabled;
@property (nonatomic, assign) BOOL identityEnabled;
@property (nonatomic, assign) BOOL recordSql;
@property (nonatomic, weak) id<MADDocumentDataProtocol> document;
@property (nonatomic, strong) MADOperation *operation;
@property (nonatomic, strong) NSMutableArray<MADOperation *> *auxiliaryOperations;
@property (nonatomic, strong) NSMutableDictionary *runtime;
@property (nonatomic, strong) PSFinishObserver *finishObserver;
@property (nonatomic, strong) NSDictionary *publicationBefore;
@property (nonatomic, strong) NSDictionary *publicationAfter;
@property (nonatomic, copy) NSString *visibleDocumentAlias;
@property (nonatomic, strong) id visibleGeneration;
@property (nonatomic, strong) NSNumber *visibleHasResult;
@property (nonatomic, strong) NSNumber *visibleNodeResultCount;
@property (nonatomic, strong) NSDictionary *cacheBefore;
@property (nonatomic, strong) NSDictionary *cacheAfter;
@property (nonatomic, strong) NSArray *errorRecords;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, assign) BOOL success;
@property (nonatomic, assign) BOOL gateFired;
@property (nonatomic, assign) BOOL released;
@property (nonatomic, assign) BOOL cancelledByGate;
@property (nonatomic, assign) BOOL sawPublished;
@property (nonatomic, strong) NSDictionary *rootStats;
@property (nonatomic, strong) NSDictionary *nodeResultsSnapshot;
@property (nonatomic, copy) NSString *statsError;
@property (nonatomic, copy) NSString *rowsPath;
@property (nonatomic, copy) NSString *nodeRowsDir;
@property (nonatomic, strong) NSArray *dumpNodeNames;
@property (nonatomic, strong) NSDictionary *nodeRowsSnapshot;
@property (nonatomic, strong) NSDictionary *streamedNodeRows;
@property (nonatomic, strong) NSArray *exportResults;
@property (nonatomic, strong) NSArray<NSString *> *cliArguments;
@property (nonatomic, strong) NSDictionary<NSString *, NSString *> *cliEnvironment;
@property (nonatomic, assign) BOOL cliDone;
@property (nonatomic, assign) NSInteger cliExitCode;
@property (nonatomic, assign) BOOL cliStarted;
@end

@implementation PSOpState
@end

@interface PSDocumentState : NSObject
@property (nonatomic, copy) NSString *alias;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *cacheDirectoryPath;
@property (nonatomic, strong) MADHeadlessDocument *document;
@property (nonatomic, strong) NSError *openError;
@end

@implementation PSDocumentState
@end

#pragma mark - Global run state

@interface PSRun : NSObject
@property (nonatomic, copy) NSString *runId;
@property (nonatomic, copy) NSString *visibleDocumentAlias;
@property (nonatomic, strong) NSDictionary *scenario;
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSDocumentState *> *documents;
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSOpState *> *operations;
@property (nonatomic, strong) NSMutableArray<PSOpState *> *operationOrder;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *eventHistory;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *triggers;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *triggerFired;
@property (nonatomic, strong) dispatch_queue_t controllerQueue;
@property (nonatomic, strong) NSCondition *condition;
@property (nonatomic, strong) NSLock *eventLogLock;
@property (nonatomic, strong) NSFileHandle *eventsHandle;
@property (nonatomic, assign) BOOL timedOut;
@property (nonatomic, assign) BOOL identityEnabled;
@property (nonatomic, assign) BOOL recordSql;
@property (nonatomic, assign) double startedAt;
@property (nonatomic, assign) double watchdogSeconds;
@end

static PSRun *gRun;

static char PSOperationStateKey;
static char PSDocumentStateKey;
static NSString * const PSThreadLeafContextKey = @"PSPayrollLabLeafContext";
static NSString * const PSThreadOpStateKey = @"PSPayrollLabOpState";

@interface PSLeafContext : NSObject
@property (nonatomic, weak) PSOpState *state;
@property (nonatomic, assign) int64_t nodeId;
@property (nonatomic, copy) NSString *nodeName;
@property (nonatomic, copy) NSString *connectionString;
@property (nonatomic, copy) NSString *expectedPrincipal;
@property (nonatomic, copy) NSString *driverName;
@end

@implementation PSLeafContext
@end

static BOOL PSValueMatches(id expected, id actual) {
	if (expected == nil || expected == [NSNull null]) return YES;
	if (actual == nil || actual == [NSNull null]) return NO;
	if ([expected isKindOfClass:[NSNumber class]] && [actual isKindOfClass:[NSNumber class]]) {
		return [expected isEqual:actual] ||
			[expected longLongValue] == [actual longLongValue];
	}
	if ([expected isKindOfClass:[NSString class]] && [actual isKindOfClass:[NSString class]]) {
		return [expected isEqualToString:actual];
	}
	return [[expected description] isEqualToString:[actual description]];
}

static BOOL PSEventMatchesCriteria(NSDictionary *event, NSDictionary *criteria) {
	if (criteria.count == 0) return NO;
	for (id key in criteria) {
		id expected = criteria[key];
		if (expected == nil || expected == [NSNull null]) continue;
		id actual = event[key];
		if (!PSValueMatches(expected, actual)) return false;
	}
	return YES;
}

@implementation PSRun

- (NSDictionary *)eventMatching:(NSDictionary *)criteria {
	if (criteria.count == 0) return nil;
	NSDictionary *found = nil;
	[self.condition lock];
	for (NSDictionary *event in self.eventHistory) {
		if (PSEventMatchesCriteria(event, criteria)) { found = event; break; }
	}
	[self.condition unlock];
	return found;
}

- (BOOL)hasEventMatching:(NSDictionary *)criteria {
	if (criteria.count == 0) return YES;
	return [self eventMatching:criteria] != nil;
}

- (NSDictionary *)emitEvent:(NSString *)event fields:(NSDictionary *)fields {
	NSDictionary *record = nil;
	// Serialize event timestamps, history publication and log writes on a
	// dedicated lock, and add to history only after the write/fsync.  Waiters
	// scan history under the condition lock, so any event they observe is
	// already in the file and cannot be overtaken by a gate-exit; the condition
	// lock itself is not held during disk I/O, so polling and wakeups continue.
	[self.eventLogLock lock];
	NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:fields ?: @{}];
	payload[@"event"] = event;
	payload[@"ts"] = PSMonotonicNow();
	payload[@"runId"] = self.runId ?: @"";
	id clean = PSSanitizeJSON(payload);
	if ([clean isKindOfClass:[NSDictionary class]]) {
		record = clean;
	}
	@try {
		NSData *data = [NSJSONSerialization dataWithJSONObject:clean ?: payload options:0 error:NULL];
		if (data != nil && self.eventsHandle != nil) {
			[self.eventsHandle writeData:data];
			[self.eventsHandle writeData:[NSData dataWithBytes:"\n" length:1]];
			[self.eventsHandle synchronizeFile];
		}
	} @catch (__unused NSException *exception) {
		// An observation write must not alter the operation being observed.
	}
	[self.condition lock];
	if (record != nil) [self.eventHistory addObject:record];
	[self.condition broadcast];
	[self.condition unlock];
	[self.eventLogLock unlock];
	if (record != nil && self.triggers.count > 0 && self.controllerQueue != nil) {
		dispatch_async(self.controllerQueue, ^{
			[self evaluateTriggersForEvent:record];
		});
	}
	return record;
}

- (void)evaluateTriggersForEvent:(NSDictionary *)event {
	for (NSUInteger i = 0; i < self.triggers.count; i++) {
		NSDictionary *trigger = self.triggers[i];
		NSDictionary *when = [trigger[@"when"] isKindOfClass:[NSDictionary class]] ? trigger[@"when"] : @{};
		if (!PSEventMatchesCriteria(event, when)) continue;
		BOOL shouldRun = NO;
		@synchronized (self) {
			NSNumber *fired = i < self.triggerFired.count ? self.triggerFired[i] : @NO;
			if (!fired.boolValue) {
				while (self.triggerFired.count <= i) [self.triggerFired addObject:@NO];
				self.triggerFired[i] = @YES;
				shouldRun = YES;
			}
		}
		if (!shouldRun) continue;
		NSString *action = [trigger[@"action"] isKindOfClass:[NSString class]] ? trigger[@"action"] : @"cancel";
		NSString *triggerId = [trigger[@"id"] isKindOfClass:[NSString class]] ? trigger[@"id"] : [NSString stringWithFormat:@"trigger-%lu", (unsigned long)i];
		if ([action isEqualToString:@"cancel"]) {
			NSString *targetAlias = [trigger[@"target"] isKindOfClass:[NSString class]] ? trigger[@"target"] : event[@"alias"];
			PSOpState *target = nil;
			[self.condition lock];
			target = targetAlias != nil ? self.operations[targetAlias] : nil;
			[self.condition unlock];
			if (target == nil) continue;
			MADOperation *operation = target.operation;
			BOOL already = NO;
			@synchronized (target) {
				NSNumber *count = target.runtime[@"cancelCalls"] ?: @0;
				already = count.integerValue > 0;
				target.runtime[@"cancelCalls"] = @(count.integerValue + 1);
				if (operation != nil && operation.isCancelled) already = YES;
			}
			@synchronized (target) { target.cancelledByGate = YES; }
			if (operation != nil) [operation cancel];
			[self emitEvent:@"cancel-called" fields:@{
				@"alias": targetAlias ?: @"",
				@"target": targetAlias ?: @"",
				@"trigger": triggerId,
				@"fromEvent": event[@"event"] ?: @"",
				@"nodeName": event[@"nodeName"] ?: @"",
				@"alreadyCancelled": @(already)
			}];
		}
	}
}

- (void)releaseWaitersForAlias:(NSString *)alias {
	BOOL changed = NO;
	[self.condition lock];
	for (PSOpState *state in self.operationOrder) {
		NSString *after = state.hold[@"releaseAfter"];
		if ([after isKindOfClass:[NSString class]] && [after isEqualToString:alias] && !state.released) {
			state.released = YES;
			changed = YES;
		}
		for (PSGate *gate in state.gates) {
			if (gate.releaseAfter.length > 0 && [gate.releaseAfter isEqualToString:alias] && !gate.released) {
				gate.released = YES;
				changed = YES;
			}
		}
	}
	if (changed) [self.condition broadcast];
	[self.condition unlock];
}

@end

#pragma mark - Document snapshot and result statistics

static NSDictionary *PSTelemetrySnapshot(MADRefreshTelemetry *telemetry) {
	if (telemetry == nil) return @{};
	NSMutableArray *identities = [NSMutableArray arrayWithCapacity:telemetry.databasesQueried.count];
	for (MADRefreshDatabaseIdentity *identity in telemetry.databasesQueried) {
		[identities addObject:@{
			@"kind": identity.kind == MADRefreshDatabaseKindSQLiteFile ? @"sqliteFile" : @"network",
			@"driver": identity.driver ?: @"",
			@"host": identity.host ?: [NSNull null],
			@"port": @(identity.port),
			@"database": identity.databaseName ?: [NSNull null],
			@"filePath": identity.filePath ?: [NSNull null],
			@"canonicalKey": identity.canonicalKey ?: @""
		}];
	}
	return @{
		@"generation": telemetry.generationIdentifier ?: @"",
		@"fullRefresh": @(telemetry.fullRefresh),
		@"liveDatabasesQueried": @(telemetry.liveDatabasesQueried),
		@"networkDatabasesQueried": @(telemetry.networkDatabasesQueried),
		@"sqliteFilesQueried": @(telemetry.sqliteFilesQueried),
		@"rowsReceived": @(telemetry.rowsReceived),
		@"timingAvailable": @(telemetry.timingAvailable),
		@"sourceExecutionSeconds": @(telemetry.sourceExecutionSeconds),
		@"localCompositionSeconds": @(telemetry.localCompositionSeconds),
		@"totalRefreshSeconds": @(telemetry.totalRefreshSeconds),
		@"publishedAt": telemetry.publishedAt != nil
			? [[NSISO8601DateFormatter new] stringFromDate:telemetry.publishedAt] : [NSNull null],
		@"databases": identities
	};
}

static NSDictionary *PSFileSnapshotForDirectory(NSURL *directory) {
	NSMutableArray *files = [NSMutableArray array];
	unsigned long long totalBytes = 0;
	if (directory != nil && directory.path.length > 0) {
		NSError *listError = nil;
		NSArray<NSString *> *names = [[NSFileManager defaultManager]
			contentsOfDirectoryAtPath:directory.path error:&listError];
		for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
			NSString *path = [directory.path stringByAppendingPathComponent:name];
			NSDictionary *attributes = [[NSFileManager defaultManager]
				attributesOfItemAtPath:path error:NULL];
			if (![[attributes fileType] isEqualToString:NSFileTypeRegular]) continue;
			unsigned long long bytes = [attributes fileSize];
			totalBytes += bytes;
			[files addObject:@{ @"name": name, @"bytes": @(bytes) }];
		}
	}
	return @{ @"directory": directory.path ?: @"",
			  @"files": files,
			  @"fileCount": @(files.count),
			  @"bytes": @(totalBytes) };
}

static NSURL *PSCacheDirectoryForDocument(id<MADDocumentDataProtocol> document) {
	if (document == nil) return nil;
	NSURL *stable = document.urlDataTableCache;
	return stable.URLByDeletingLastPathComponent;
}

static NSDictionary *PSCacheSnapshotForDocument(id<MADDocumentDataProtocol> document) {
	return PSFileSnapshotForDirectory(PSCacheDirectoryForDocument(document));
}

static NSDictionary *PSPublicationSnapshot(id<MADDocumentDataProtocol> document) {
	MADDataResult *current = document.currentResult;
	MADDataResult *pending = document.pendingResult;
	NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
	snapshot[@"generation"] = current.identifier ?: [NSNull null];
	snapshot[@"rootRows"] = @(current.numberOfRows);
	snapshot[@"hasResult"] = @(current != nil);
	snapshot[@"pending"] = @(pending != nil);
	snapshot[@"pendingGeneration"] = pending.identifier ?: [NSNull null];
	snapshot[@"didRefresh"] = @(document.didRefresh);
	NSDictionary<NSNumber *, MADDataResult *> *nodes = document.nodeResults ?: @{};
	NSMutableArray *nodeEntries = [NSMutableArray array];
	for (NSNumber *key in [nodes.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
		MADDataResult *result = nodes[key];
		[nodeEntries addObject:@{
			@"id": key,
			@"generation": result.identifier ?: [NSNull null],
			@"rows": @(result.numberOfRows),
			@"telemetryGeneration": result.refreshTelemetry.generationIdentifier ?: @""
		}];
	}
	snapshot[@"nodeResultCount"] = @(nodes.count);
	snapshot[@"nodeGenerations"] = nodeEntries;
	if ([document respondsToSelector:@selector(renderQueryIdentifier)]) {
		snapshot[@"selectedQueryIdentifier"] = @([(id)document renderQueryIdentifier]);
	}
	MADRefreshTelemetry *telemetry = current.refreshTelemetry;
	if (telemetry == nil && [document respondsToSelector:@selector(refreshTelemetryForResult:)]) {
		telemetry = [(id)document refreshTelemetryForResult:current];
	}
	snapshot[@"rootTelemetry"] = telemetry != nil ? PSTelemetrySnapshot(telemetry) : @{};
	return snapshot;
}

static BOOL PSIsStrictDecimal(NSString *string) {
	if (string.length == 0) return NO;
	NSUInteger index = 0;
	if ([string characterAtIndex:index] == '+' || [string characterAtIndex:index] == '-') index++;
	BOOL sawDigit = NO;
	while (index < string.length) {
		unichar c = [string characterAtIndex:index];
		if (c >= '0' && c <= '9') { sawDigit = YES; index++; } else break;
	}
	if (!sawDigit) return NO;
	if (index < string.length && [string characterAtIndex:index] == '.') {
		index++;
		BOOL fractionDigit = NO;
		while (index < string.length) {
			unichar c = [string characterAtIndex:index];
			if (c >= '0' && c <= '9') { fractionDigit = YES; index++; } else break;
		}
		if (!fractionDigit) return NO;
	}
	if (index < string.length && ([string characterAtIndex:index] == 'e' || [string characterAtIndex:index] == 'E')) {
		index++;
		if (index < string.length && ([string characterAtIndex:index] == '+' || [string characterAtIndex:index] == '-')) index++;
		BOOL exponentDigit = NO;
		while (index < string.length) {
			unichar c = [string characterAtIndex:index];
			if (c >= '0' && c <= '9') { exponentDigit = YES; index++; } else break;
		}
		if (!exponentDigit) return NO;
	}
	return index == string.length;
}

static NSString *PSDecimalString(NSDecimalNumber *value) {
	return value.stringValue ?: @"0";
}

static NSDictionary *PSResultStatistics(MADReportExportSource *source) {
	NSMutableDictionary *stats = [NSMutableDictionary dictionary];
	stats[@"rowCount"] = @(source.numberOfRows);
	NSArray<NSString *> *columnKeys = source.columnKeys ?: @[];
	NSMutableArray *columns = [NSMutableArray arrayWithCapacity:columnKeys.count];
	NSMutableDictionary *sums = [NSMutableDictionary dictionary];
	NSMutableDictionary *nonNullCounts = [NSMutableDictionary dictionary];
	NSMutableDictionary *nullCounts = [NSMutableDictionary dictionary];
	NSMutableDictionary *numericValid = [NSMutableDictionary dictionary];
	NSMutableDictionary *distinctValues = [NSMutableDictionary dictionary];
	NSMutableDictionary *distinctCapped = [NSMutableDictionary dictionary];

	NSDictionary<NSString *, NSNumber *> *distinctWanted = nil;
	{
		NSMutableDictionary *wanted = [NSMutableDictionary dictionary];
		for (NSString *name in PSDistinctColumns()) wanted[name] = @YES;
		distinctWanted = wanted;
	}
	NSLocale *posix = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
	for (NSString *key in columnKeys) {
		NSString *type = [source columnType:key];
		[columns addObject:@{ @"key": key,
							  @"name": [source columnName:key] ?: key,
							  @"type": type ?: [NSNull null] }];
		sums[key] = [NSDecimalNumber zero];
		nonNullCounts[key] = @0;
		nullCounts[key] = @0;
		numericValid[key] = @YES;
		if (distinctWanted[PSNormalizedColumn(key)]) {
			distinctValues[key] = [NSMutableSet set];
			distinctCapped[key] = @NO;
		}
	}
	stats[@"columns"] = columns;

	NSEnumerator<NSDictionary<NSString *, id> *> *enumerator = [source rowEnumerator];
	for (NSDictionary *row in enumerator) {
		@autoreleasepool {
			for (NSString *key in columnKeys) {
				id raw = row[key];
				if (raw == nil || raw == [NSNull null]) {
					nullCounts[key] = @([nullCounts[key] unsignedIntegerValue] + 1);
					continue;
				}
				nonNullCounts[key] = @([nonNullCounts[key] unsignedIntegerValue] + 1);
				NSString *string = [source stringForValue:raw columnKey:key];
				if (string == nil) string = @"";
				if ([numericValid[key] boolValue]) {
					if (!PSIsStrictDecimal(string)) {
						numericValid[key] = @NO;
					} else {
						NSDecimalNumber *number = [NSDecimalNumber decimalNumberWithString:string locale:posix];
						if (number == nil || [number isEqualToNumber:[NSDecimalNumber notANumber]]) {
							numericValid[key] = @NO;
						} else {
							sums[key] = [sums[key] decimalNumberByAdding:number];
						}
					}
				}
				NSMutableSet *set = distinctValues[key];
				if (set != nil) {
					if (set.count < 4096) {
						[set addObject:string];
					} else if (set.count == 4096) {
						distinctCapped[key] = @YES;
					}
				}
			}
		}
	}

	NSMutableDictionary *decimalSums = [NSMutableDictionary dictionary];
	NSMutableDictionary *distinctCounts = [NSMutableDictionary dictionary];
	NSMutableDictionary *distinctLists = [NSMutableDictionary dictionary];
	for (NSString *key in columnKeys) {
		if ([numericValid[key] boolValue] && [nonNullCounts[key] unsignedIntegerValue] > 0) {
			decimalSums[key] = PSDecimalString(sums[key]);
		}
		NSMutableSet *set = distinctValues[key];
		if (set != nil) {
			distinctCounts[key] = [distinctCapped[key] boolValue] ? @(-1) : @(set.count);
			if (![distinctCapped[key] boolValue] && set.count <= 16) {
				distinctLists[key] = [[set allObjects] sortedArrayUsingSelector:@selector(compare:)];
			}
		}
	}
	stats[@"decimalSums"] = decimalSums;
	stats[@"nonNullCounts"] = nonNullCounts;
	stats[@"nullCounts"] = nullCounts;
	stats[@"distinctCounts"] = distinctCounts;
	stats[@"distinctValues"] = distinctLists;
	return stats;
}

static NSDictionary *PSNodeResultsSnapshot(id<MADDocumentDataProtocol> document) {
	NSMutableDictionary<NSNumber *, NSString *> *names = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			names[@(query.identifier)] = query.name ?: @"";
		}
	}
	NSMutableArray *nodes = [NSMutableArray array];
	NSDictionary<NSNumber *, MADDataResult *> *results = document.nodeResults ?: @{};
	NSArray<NSNumber *> *keys = [results.allKeys sortedArrayUsingSelector:@selector(compare:)];
	for (NSNumber *key in keys) {
		MADDataResult *result = results[key];
		[nodes addObject:@{ @"id": key,
							@"name": names[key] ?: @"",
							@"rows": @(result.numberOfRows),
							@"generation": result.identifier ?: [NSNull null] }];
	}
	return @{ @"nodes": nodes };
}

static NSArray *PSErrorRecords(NSArray<NSError *> *errors) {
	NSMutableArray *records = [NSMutableArray array];
	for (NSError *error in errors ?: @[]) {
		NSMutableDictionary *record = [NSMutableDictionary dictionary];
		record[@"domain"] = error.domain ?: @"";
		record[@"code"] = @(error.code);
		record[@"description"] = error.localizedDescription ?: @"";
		if (error.localizedFailureReason.length > 0) record[@"reason"] = error.localizedFailureReason;
		NSDictionary *userInfo = error.userInfo;
		id reasonCode = userInfo[@"code"];
		if ([reasonCode isKindOfClass:[NSString class]]) record[@"errorCode"] = reasonCode;
		NSString *sourceName = userInfo[MADOperationRefreshSourceNameKey];
		if ([sourceName isKindOfClass:[NSString class]]) record[@"sourceName"] = sourceName;
		id sourceQuery = userInfo[MADOperationRefreshSourceQueryIdentifierKey];
		if (sourceQuery != nil) record[@"sourceQueryId"] = sourceQuery;
		NSString *connectionString = userInfo[MADOperationRefreshSourceConnectionStringKey];
		if ([connectionString isKindOfClass:[NSString class]]) record[@"sourceConnectionString"] = connectionString;
		NSError *underlying = userInfo[NSUnderlyingErrorKey];
		if ([underlying isKindOfClass:[NSError class]]) {
			record[@"underlyingDomain"] = underlying.domain ?: @"";
			record[@"underlyingCode"] = @(underlying.code);
			record[@"underlyingDescription"] = underlying.localizedDescription ?: @"";
		}
		[records addObject:record];
	}
	return records;
}

#pragma mark - Gates, state lookup and observers

static BOOL PSGatePointMatches(PSGate *gate, NSString *callPoint) {
	if (![gate.point isKindOfClass:[NSString class]] || gate.point.length == 0) return NO;
	if ([gate.point isEqualToString:callPoint]) return YES;
	if ([callPoint isEqualToString:@"publish-before-commit"] && [gate.point isEqualToString:@"publish"]) return YES;
	if ([callPoint isEqualToString:@"publish-commit-inside"] && [gate.point isEqualToString:@"commit"]) return YES;
	return NO;
}

static NSArray<PSGate *> *PSGatesFromConfiguration(NSDictionary *configuration) {
	NSMutableArray<PSGate *> *raw = [NSMutableArray array];
	if ([configuration[@"hold"] isKindOfClass:[NSDictionary class]]) {
		[raw addObject:configuration[@"hold"]];
	}
	if ([configuration[@"holds"] isKindOfClass:[NSArray class]]) {
		for (id entry in configuration[@"holds"]) {
			if ([entry isKindOfClass:[NSDictionary class]]) [raw addObject:entry];
		}
	}
	NSMutableArray<PSGate *> *gates = [NSMutableArray arrayWithCapacity:raw.count];
	for (NSUInteger i = 0; i < raw.count; i++) {
		NSDictionary *dictionary = raw[i];
		PSGate *gate = [[PSGate alloc] init];
		gate.config = dictionary;
		gate.index = (NSInteger)i;
		gate.point = [dictionary[@"point"] isKindOfClass:[NSString class]] ? dictionary[@"point"] : @"";
		id queryId = dictionary[@"queryId"];
		if ([queryId isKindOfClass:[NSNumber class]]) gate.queryId = queryId;
		else if ([queryId isKindOfClass:[NSString class]]) gate.queryId = @([queryId longLongValue]);
		gate.source = [dictionary[@"source"] isKindOfClass:[NSString class]] ? dictionary[@"source"] : nil;
		gate.holdMilliseconds = [dictionary[@"holdMilliseconds"] doubleValue];
		gate.cancelWhileHeld = [dictionary[@"cancelWhileHeld"] boolValue];
		gate.cancelTargetAlias = [dictionary[@"cancelTarget"] isKindOfClass:[NSString class]]
			? dictionary[@"cancelTarget"] : nil;
		gate.releaseAfter = [dictionary[@"releaseAfter"] isKindOfClass:[NSString class]]
			? dictionary[@"releaseAfter"] : nil;
		gate.releaseOnEvent = [dictionary[@"releaseOnEvent"] isKindOfClass:[NSDictionary class]]
			? dictionary[@"releaseOnEvent"] : nil;
		gate.releaseFile = [dictionary[@"releaseFile"] isKindOfClass:[NSString class]]
			? dictionary[@"releaseFile"] : nil;
		gate.signalFile = [dictionary[@"signalFile"] isKindOfClass:[NSString class]]
			? dictionary[@"signalFile"] : nil;
		[gates addObject:gate];
	}
	return gates;
}

static PSOpState *PSThreadOpState(void) {
	return [NSThread currentThread].threadDictionary[PSThreadOpStateKey];
}

static PSOpState *PSStateForOperation(MADOperation *operation) {
	if (operation == nil) return nil;
	PSOpState *state = objc_getAssociatedObject(operation, &PSOperationStateKey);
	if (state != nil) return state;
	PSRun *run = gRun;
	if (run == nil) return nil;
	[run.condition lock];
	for (PSOpState *candidate in run.operationOrder) {
		if ([candidate.kind isEqualToString:@"cli"] && candidate.started && !candidate.finished &&
			candidate.operation == nil) {
			candidate.operation = operation;
			objc_setAssociatedObject(operation, &PSOperationStateKey, candidate,
									 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			state = candidate;
			break;
		}
	}
	[run.condition unlock];
	return state;
}

static PSOpState *PSStateForDocument(id document) {
	PSRun *run = gRun;
	if (run == nil || document == nil) return nil;
	PSOpState *found = nil;
	[run.condition lock];
	for (PSOpState *candidate in run.operationOrder) {
		if (!candidate.finished && candidate.document == document) {
			found = candidate;
			break;
		}
	}
	[run.condition unlock];
	return found;
}

static void PSSignalFile(NSString *path, NSString *text) {
	if (![path isKindOfClass:[NSString class]] || path.length == 0) return;
	[[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent
							  withIntermediateDirectories:YES
											   attributes:@{ NSFilePosixPermissions: @(0700) } error:NULL];
	NSData *data = [text ?: @"" dataUsingEncoding:NSUTF8StringEncoding];
	[[NSFileManager defaultManager] createFileAtPath:path contents:data
										 attributes:@{ NSFilePosixPermissions: @(0600) }];
}

static void PSPerformCancel(PSRun *run, PSOpState *target, NSString *triggerName,
							NSDictionary *extraFields) {
	if (target == nil) return;
	MADOperation *operation = target.operation;
	BOOL already = NO;
	@synchronized (target) {
		NSNumber *count = target.runtime[@"cancelCalls"] ?: @0;
		already = count.integerValue > 0;
		target.runtime[@"cancelCalls"] = @(count.integerValue + 1);
		if (operation != nil && operation.isCancelled) already = YES;
		target.cancelledByGate = YES;
	}
	if (operation != nil) [operation cancel];
	NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithDictionary:extraFields ?: @{}];
	fields[@"alias"] = target.alias ?: @"";
	fields[@"target"] = target.alias ?: @"";
	fields[@"trigger"] = triggerName ?: @"gate";
	fields[@"alreadyCancelled"] = @(already);
	[run emitEvent:@"cancel-called" fields:fields];
}

static void PSWaitAtGate(PSRun *run, PSOpState *state, NSString *point,
						  int64_t nodeId, NSString *nodeName, NSString *source) {
	if (state == nil || state.gates.count == 0 || run == nil) return;
	for (PSGate *gate in state.gates) {
		if (!PSGatePointMatches(gate, point)) continue;
		if (gate.queryId != nil && gate.queryId.longLongValue != nodeId) continue;
		if (gate.source.length > 0) {
			if (nodeName.length == 0 ||
				[nodeName rangeOfString:gate.source options:NSCaseInsensitiveSearch].location == NSNotFound) {
				continue;
			}
		}
		@synchronized (gate) {
			if (gate.fired) continue;
			gate.fired = YES;
		}
		NSString *gateId = [NSString stringWithFormat:@"%@:%@:%ld:%lld",
							state.alias ?: @"", point ?: @"", (long)gate.index, (long long)nodeId];
		NSDictionary *enterRecord = [run emitEvent:@"gate-enter" fields:@{
			@"alias": state.alias,
			@"gateId": gateId,
			@"point": point,
			@"configuredPoint": gate.point ?: @"",
			@"gateIndex": @(gate.index),
			@"nodeId": @(nodeId),
			@"nodeName": nodeName ?: @"",
			@"source": source ?: @""
		}];
		NSNumber *enterTs = [enterRecord[@"ts"] isKindOfClass:[NSNumber class]]
			? enterRecord[@"ts"] : nil;
		// Measure from the timestamp actually recorded for gate-enter, not from
		// before the lock wait inside emitEvent, so a busy log writer cannot make
		// elapsedMs exceed the recorded enter-to-exit delta.
		double gateEnteredAt = enterTs != nil ? enterTs.doubleValue : PSMonotonicNow().doubleValue;
		if (gate.signalFile.length > 0) {
			PSSignalFile(gate.signalFile, [NSString stringWithFormat:@"%@\n", point]);
		}
		if (gate.cancelWhileHeld) {
			PSOpState *target = state;
			NSString *targetAlias = gate.cancelTargetAlias.length > 0 ? gate.cancelTargetAlias : state.alias;
			if (![targetAlias isEqualToString:state.alias]) {
				[run.condition lock];
				PSOpState *candidate = run.operations[targetAlias];
				[run.condition unlock];
				if (candidate != nil) target = candidate;
			}
			__weak PSRun *weakRun = run;
			__weak PSOpState *weakTarget = target;
			dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
				PSRun *strongRun = weakRun;
				PSOpState *strongTarget = weakTarget;
				if (strongRun == nil || strongTarget == nil) return;
				PSPerformCancel(strongRun, strongTarget, @"gate", @{
					@"point": point ?: @"",
					@"nodeId": @(nodeId),
					@"nodeName": nodeName ?: @""
				});
				@synchronized (gate) { gate.cancelIssued = YES; }
				[strongRun.condition lock];
				[strongRun.condition broadcast];
				[strongRun.condition unlock];
			});
		}
		BOOL hasReleaseCondition = gate.releaseAfter.length > 0 ||
			(gate.releaseOnEvent.count > 0) || gate.releaseFile.length > 0 ||
			gate.holdMilliseconds > 0;
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(run.watchdogSeconds, 1.0)];
		NSDate *holdStarted = nil;
		NSString *releaseReason = nil;
		NSDictionary *releaseEvent = nil;
		BOOL cancelIssuedSeen = NO;
		while (!run.timedOut && [deadline timeIntervalSinceNow] > 0) {
			BOOL release = YES;
			NSMutableArray<NSString *> *reasons = [NSMutableArray array];
			if (gate.releaseAfter.length > 0) {
				[run.condition lock];
				PSOpState *prior = run.operations[gate.releaseAfter];
				BOOL priorDone = (prior == nil) || prior.finished || prior.released || gate.released;
				[run.condition unlock];
				if (!priorDone) release = NO;
				else [reasons addObject:@"releaseAfter"];
			}
			if (release && gate.releaseOnEvent.count > 0) {
				NSDictionary *matched = [run eventMatching:gate.releaseOnEvent];
				if (matched == nil) release = NO;
				else {
					releaseEvent = matched;
					[reasons addObject:@"releaseOnEvent"];
				}
			}
			if (release && gate.releaseFile.length > 0) {
				if (![[NSFileManager defaultManager] fileExistsAtPath:gate.releaseFile]) release = NO;
				else [reasons addObject:@"releaseFile"];
			}
			if (release && gate.holdMilliseconds > 0) {
				NSDate *now = [NSDate date];
				if (holdStarted == nil) holdStarted = now;
				if (([now timeIntervalSinceDate:holdStarted] * 1000.0 >= gate.holdMilliseconds)) {
					[reasons addObject:@"holdMilliseconds"];
				} else {
					release = NO;
				}
			}
			if (gate.cancelWhileHeld && !hasReleaseCondition) {
				BOOL issued = NO;
				@synchronized (gate) { issued = gate.cancelIssued; }
				if (issued) {
					cancelIssuedSeen = YES;
					[reasons addObject:@"cancelIssued"];
				} else {
					release = NO;
				}
			}
			if (release) {
				releaseReason = reasons.count > 0 ? [reasons componentsJoinedByString:@"+"] : @"unconditional";
				break;
			}
			[run.condition lock];
			[run.condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
			[run.condition unlock];
		}
		if (releaseReason == nil) {
			releaseReason = run.timedOut ? @"timeout" : @"deadline";
		}
		if (gate.cancelWhileHeld) {
			while (!run.timedOut && [deadline timeIntervalSinceNow] > 0) {
				BOOL issued = NO;
				@synchronized (gate) { issued = gate.cancelIssued; }
				if (issued) { cancelIssuedSeen = YES; break; }
				[run.condition lock];
				[run.condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
				[run.condition unlock];
			}
		}
		double gateExitedAt = PSMonotonicNow().doubleValue;
		NSMutableDictionary *exitFields = [NSMutableDictionary dictionaryWithDictionary:@{
			@"alias": state.alias,
			@"gateId": gateId,
			@"point": point,
			@"configuredPoint": gate.point ?: @"",
			@"gateIndex": @(gate.index),
			@"nodeId": @(nodeId),
			@"nodeName": nodeName ?: @"",
			@"releaseReason": releaseReason ?: @"unknown",
			@"elapsedMs": @((gateExitedAt - gateEnteredAt) * 1000.0),
			@"cancelIssued": @(cancelIssuedSeen),
			@"timedOut": @(run.timedOut)
		}];
		if (releaseEvent != nil) {
			exitFields[@"releaseEvent"] = releaseEvent[@"event"] ?: @"";
			exitFields[@"releaseEventAlias"] = releaseEvent[@"alias"] ?: @"";
			if (releaseEvent[@"ts"] != nil) exitFields[@"releaseEventTs"] = releaseEvent[@"ts"];
			if (releaseEvent[@"point"] != nil) exitFields[@"releaseEventPoint"] = releaseEvent[@"point"];
		}
		[run emitEvent:@"gate-exit" fields:exitFields];
	}
}

static NSDictionary *PSFinishStateSnapshot(PSOpState *state) {
	id<MADDocumentDataProtocol> document = state.document;
	NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
	if (document == nil) return snapshot;
	NSDictionary *publication = PSPublicationSnapshot(document);
	snapshot[@"currentGeneration"] = publication[@"generation"] ?: [NSNull null];
	snapshot[@"hasResult"] = publication[@"hasResult"] ?: @NO;
	snapshot[@"pending"] = publication[@"pending"] ?: @NO;
	snapshot[@"nodeResultCount"] = publication[@"nodeResultCount"] ?: @0;
	NSDictionary *cache = PSCacheSnapshotForDocument(document);
	snapshot[@"cacheFiles"] = cache[@"files"] ?: @[];
	snapshot[@"cacheFileCount"] = cache[@"fileCount"] ?: @0;
	snapshot[@"cacheBytes"] = cache[@"bytes"] ?: @0;
	return snapshot;
}

@interface PSHarnessCredentialsOperation : MADOperation <MADOperationHoldsCredentialsProtocol>
@property (nonatomic, strong) MADCredential *heldCredential;
@end

@implementation PSHarnessCredentialsOperation
- (BOOL)isAsynchronous { return YES; }
- (void)execute { [self finish]; }
- (MADCredential *)credentials { return self.heldCredential; }
- (BOOL)gotCredentials { return self.heldCredential != nil; }
- (BOOL)manuallyInputtedCredentials { return NO; }
@end

@interface PSFinishObserver : NSObject <MADOperationObserver>
@property (nonatomic, weak) PSRun *run;
@property (nonatomic, weak) PSOpState *state;
@end

@implementation PSFinishObserver
- (void)operationDidStart:(MADOperation *)operation {
	(void)operation;
	PSRun *run = self.run;
	PSOpState *state = self.state;
	if (run == nil || state == nil) return;
	[run emitEvent:@"operation-start-observer" fields:@{ @"alias": state.alias ?: @"" }];
}
- (void)operation:(MADOperation *)operation didProduceOperation:(NSOperation *)newOperation {
	(void)operation;
	(void)newOperation;
}
- (void)operationDidFinish:(MADOperation *)operation errors:(NSArray<NSError *> *)errors {
	PSRun *run = self.run;
	PSOpState *state = self.state;
	if (run == nil || state == nil) return;
	NSInteger count = 0;
	@synchronized (state) {
		NSNumber *previous = state.runtime[@"finishObserverCount"] ?: @0;
		count = previous.integerValue + 1;
		state.runtime[@"finishObserverCount"] = @(count);
	}
	NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithDictionary:
		PSFinishStateSnapshot(state)];
	fields[@"alias"] = state.alias ?: @"";
	fields[@"errorCount"] = @(errors.count);
	fields[@"observerCount"] = @(count);
	fields[@"operationCancelled"] = @(operation.isCancelled);
	[run emitEvent:@"operation-finish-observer" fields:fields];
}
@end

#pragma mark - Driver identity observation (swizzled only in this tool)

typedef BOOL (*PSExecuteIMP)(id, SEL, NSString *, NSArray *, id, id, NSError **);

static NSString *PSIdentityFromSQLite(id selfObj, id dbconn, PSExecuteIMP original) {
	NSError *error = nil;
	MADDataTableVirtual *table = [[MADDataTableVirtual alloc] initWithId:1];
	BOOL ok = original(selfObj, @selector(executeSQL:fieldKeys:onConnection:intoResultTable:withError:),
					   @"SELECT 'sqlite3' AS mad_identity", @[ @"mad_identity" ], dbconn, table, &error);
	if (!ok) return nil;
	NSDictionary *row = [table objectAtRow:0];
	if (![row isKindOfClass:[NSDictionary class]]) return nil;
	id value = row[@"mad_identity"];
	if (value == nil) value = row.allValues.firstObject;
	return PSToString(value);
}

static NSString *PSIdentityLine(id selfObj, id dbconn, PSExecuteIMP original) {
	NSError *error = nil;
	MADDataTableVirtual *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSString *driver = NSStringFromClass([selfObj class]);
	NSString *query = nil;
	if ([driver rangeOfString:@"Postgres"].location != NSNotFound) {
		query = @"SELECT current_user || '|' || current_database() || '|' || pg_backend_pid()::text AS mad_identity";
	} else {
		query = @"SELECT CONCAT(CURRENT_USER(), '|', DATABASE(), '|', CONNECTION_ID()) AS mad_identity";
	}
	BOOL ok = original(selfObj, @selector(executeSQL:fieldKeys:onConnection:intoResultTable:withError:),
					   query, @[ @"mad_identity" ], dbconn, table, &error);
	if (!ok) return nil;
	NSDictionary *row = [table objectAtRow:0];
	if (![row isKindOfClass:[NSDictionary class]]) return nil;
	id value = row[@"mad_identity"];
	if (value == nil) value = row.allValues.firstObject;
	return PSToString(value);
}

static NSString *PSTDSIdentity(id processWrapper) {
	if (processWrapper == nil) return nil;
	void *raw = NULL;
	@try {
		raw = [processWrapper process];
	} @catch (__unused NSException *exception) {
		return nil;
	}
	DBPROCESS *db = (DBPROCESS *)raw;
	if (db == NULL) return nil;
	const char *sql = "SELECT SUSER_SNAME() + '|' + DB_NAME() + '|' + CAST(@@SPID AS varchar(20)) AS mad_identity";
	if (dbcmd(db, sql) != SUCCEED) return nil;
	if (dbsqlexec(db) != SUCCEED) {
		dbcancel(db);
		return nil;
	}
	NSString *identity = nil;
	RETCODE result;
	while ((result = dbresults(db)) != NO_MORE_RESULTS) {
		if (result == FAIL) break;
		if (dbnumcols(db) < 1) continue;
		char buffer[512];
		memset(buffer, 0, sizeof(buffer));
		DBINT nullValue = -1;
		if (dbbind(db, 1, NTBSTRINGBIND, (DBINT)(sizeof(buffer) - 1), (BYTE *)buffer) != SUCCEED) continue;
		if (dbnullbind(db, 1, &nullValue) != SUCCEED) continue;
		STATUS rowStatus;
		while ((rowStatus = dbnextrow(db)) != NO_MORE_ROWS) {
			if (rowStatus == FAIL) break;
			if (nullValue != -1) {
				NSString *candidate = [NSString stringWithUTF8String:buffer];
				if (candidate.length > 0) identity = candidate;
			}
		}
		if (rowStatus == FAIL) break;
	}
	if (result == FAIL) dbcancel(db);
	return identity;
}

static NSString *PSConnectionStringOf(id selfObj) {
	@try {
		id databaseConnection = [selfObj valueForKey:@"databaseConnection"];
		if (databaseConnection != nil) {
			id value = [databaseConnection valueForKey:@"connectionString"];
			if ([value isKindOfClass:[NSString class]]) return value;
		}
	} @catch (__unused NSException *exception) {
	}
	return nil;
}

static void PSRecordIdentity(PSRun *run, PSOpState *state, PSLeafContext *leaf,
							 NSString *identity, NSString *errorText) {
	if (!run.identityEnabled || state == nil) return;
	NSMutableDictionary *fields = [NSMutableDictionary dictionary];
	fields[@"alias"] = state.alias;
	fields[@"nodeId"] = @(leaf.nodeId);
	fields[@"nodeName"] = leaf.nodeName ?: @"";
	fields[@"expectedPrincipal"] = leaf.expectedPrincipal ?: @"";
	fields[@"driver"] = leaf.driverName ?: @"";
	fields[@"connectionString"] = leaf.connectionString ?: @"";
	if (identity.length > 0) {
		NSArray<NSString *> *parts = [identity componentsSeparatedByString:@"|"];
		if (parts.count >= 3) {
			fields[@"principal"] = parts[0];
			fields[@"database"] = parts[1];
			fields[@"session"] = parts[2];
		} else {
			fields[@"principal"] = identity;
			fields[@"database"] = leaf.driverName ?: @"";
			fields[@"session"] = @"in-process";
		}
	} else {
		fields[@"principal"] = [NSNull null];
		fields[@"database"] = [NSNull null];
		fields[@"session"] = [NSNull null];
		fields[@"identityError"] = errorText ?: @"identity query failed";
	}
	[run emitEvent:@"identity" fields:fields];
}

static BOOL PSWrappedExecute(PSRun *run, PSOpState *state, PSLeafContext *leaf,
							 id selfObj, SEL selector, NSString *sql, NSArray *fieldKeys,
							 id dbconn, id table, NSError **error, PSExecuteIMP original,
							 NSString *kind) {
	if (run == nil) {
		return original(selfObj, selector, sql, fieldKeys, dbconn, table, error);
	}
	if (state == nil) state = PSThreadOpState();
	if (state == nil && run != nil) {
		[run.condition lock];
		for (PSOpState *candidate in run.operationOrder) {
			if ([candidate.kind isEqualToString:@"cli"] && candidate.started && !candidate.finished) {
				state = candidate;
				break;
			}
		}
		[run.condition unlock];
	}
	if (state == nil) {
		NSMutableDictionary *unattributed = [NSMutableDictionary dictionaryWithDictionary:@{
			@"driver": kind ?: @"", @"connectionString": PSConnectionStringOf(selfObj) ?: @"" }];
		if (run.recordSql && sql.length > 0) unattributed[@"sql"] = sql;
		[run emitEvent:@"execute-unattributed" fields:unattributed];
		return original(selfObj, selector, sql, fieldKeys, dbconn, table, error);
	}
	if (leaf == nil) {
		// MADQL and other direct driver execution have no composed leaf context;
		// attribute the identity observation to the operation thread's state.
		leaf = [[PSLeafContext alloc] init];
		leaf.state = state;
		leaf.nodeId = 0;
		leaf.nodeName = @"";
		leaf.connectionString = PSConnectionStringOf(selfObj) ?: @"";
		MADCredential *expectedCredential = state.fallbackCredential;
		if (expectedCredential == nil && state.credentialsByQueryIdentifier.count > 0) {
			expectedCredential = state.credentialsByQueryIdentifier.allValues.firstObject;
		}
		if (expectedCredential == nil && state.credentialsByConnectionString.count > 0) {
			expectedCredential = state.credentialsByConnectionString.allValues.firstObject;
		}
		leaf.expectedPrincipal = expectedCredential.username ?: @"";
		leaf.driverName = kind ?: @"";
	}
	PSWaitAtGate(run, state, @"execute", leaf.nodeId, leaf.nodeName, leaf.nodeName);
	NSString *identity = nil;
	NSString *identityError = nil;
	if (run.identityEnabled) {
		@try {
			if ([kind isEqualToString:@"SQLite"]) {
				identity = PSIdentityFromSQLite(selfObj, dbconn, original);
			} else if ([kind isEqualToString:@"SQLServer"]) {
				identity = PSTDSIdentity(dbconn);
			} else {
				identity = PSIdentityLine(selfObj, dbconn, original);
			}
		} @catch (NSException *exception) {
			identity = nil;
			identityError = exception.reason ?: @"identity exception";
		}
		if (identity.length == 0 && identityError == nil) identityError = @"identity query returned no row";
		PSRecordIdentity(run, state, leaf, identity, identityError);
	}
	NSUInteger sqlLength = sql.length;
	NSMutableDictionary *startFields = [NSMutableDictionary dictionaryWithDictionary:@{ @"alias": state.alias,
											  @"nodeId": @(leaf.nodeId),
											  @"nodeName": leaf.nodeName ?: @"",
											  @"driver": leaf.driverName ?: @"",
											  @"expectedPrincipal": leaf.expectedPrincipal ?: @"",
											  @"connectionString": leaf.connectionString ?: @"",
											  @"sqlLength": @(sqlLength) }];
	if (run.recordSql && sql.length > 0) startFields[@"sql"] = sql;
	[run emitEvent:@"execute-start" fields:startFields];
	PSWaitAtGate(run, state, @"execute-start", leaf.nodeId, leaf.nodeName, leaf.nodeName);
	// Legacy deterministic in-flight cancellation timer; event triggers are the
	// preferred synchronization and new scenarios do not use this field.
	id duringValue = state.hold[@"cancelDuringExecuteMilliseconds"];
	if ([duringValue isKindOfClass:[NSNumber class]] && [duringValue doubleValue] > 0) {
		double milliseconds = [duringValue doubleValue];
		PSOpState *capturedState = state;
		PSRun *capturedRun = run;
		PSLeafContext *capturedLeaf = leaf;
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(milliseconds * NSEC_PER_MSEC)),
					   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			if (capturedState.operation == nil || capturedState.operation.isCancelled) return;
			[capturedState.operation cancel];
			capturedState.cancelledByGate = YES;
			[capturedRun emitEvent:@"cancel-called" fields:@{
				@"alias": capturedState.alias, @"point": @"execute-running",
				@"nodeId": @(capturedLeaf.nodeId), @"nodeName": capturedLeaf.nodeName ?: @"" }];
		});
	}
	NSError * __autoreleasing localError = nil;
	BOOL ok = original(selfObj, selector, sql, fieldKeys, dbconn, table, error != NULL ? error : &localError);
	NSError *reported = error != NULL ? *error : localError;
	[run emitEvent:@"execute-fetch-return" fields:@{
		@"alias": state.alias,
		@"nodeId": @(leaf.nodeId),
		@"nodeName": leaf.nodeName ?: @"",
		@"success": @(ok)
	}];
	PSWaitAtGate(run, state, @"execute-end", leaf.nodeId, leaf.nodeName, leaf.nodeName);
	NSMutableDictionary *endFields = [NSMutableDictionary dictionaryWithDictionary:@{
		@"alias": state.alias,
		@"nodeId": @(leaf.nodeId),
		@"nodeName": leaf.nodeName ?: @"",
		@"success": @(ok),
	}];
	if (!ok) {
		NSString *description = reported.localizedDescription ?: @"execute failed";
		NSString *reason = reported.localizedFailureReason;
		if (reason.length > 0) description = [description stringByAppendingFormat: @": %@", reason];
		endFields[@"errorDescription"] = description;
	}
	[run emitEvent:@"execute-end" fields:endFields];
	return ok;
}

static void PSInstallExecuteSwizzle(Class driverClass, NSString *kind) {
	SEL selector = @selector(executeSQL:fieldKeys:onConnection:intoResultTable:withError:);
	Method method = class_getInstanceMethod(driverClass, selector);
	if (method == NULL) return;
	PSExecuteIMP original = (PSExecuteIMP)method_getImplementation(method);
	NSString *kindCopy = [kind copy];
	IMP replacement = imp_implementationWithBlock(^BOOL(id selfObj, NSString *sql, NSArray *fieldKeys,
													   id dbconn, id table, NSError **error) {
		PSRun *run = gRun;
		PSLeafContext *leaf = [[NSThread currentThread].threadDictionary objectForKey:PSThreadLeafContextKey];
		PSOpState *state = leaf.state;
		if (run == nil) {
			return original(selfObj, selector, sql, fieldKeys, dbconn, table, error);
		}
		return PSWrappedExecute(run, state, leaf, selfObj, selector, sql, fieldKeys,
								dbconn, table, error, original, kindCopy);
	});
	method_setImplementation(method, replacement);
}

static void PSInstallComposerSqlRecorder(void) {
	SEL selector = @selector(executeSQL:fieldKeys:onConnection:intoResultTable:transactionSet:returnsResults:binaryBindings:withError:);
	Method method = class_getInstanceMethod([MADDatabaseSqlite3 class], selector);
	if (method == NULL) return;
	BOOL (*original)(id, SEL, NSString *, NSArray *, id, id, BOOL, BOOL, id, NSError **) =
		(BOOL (*)(id, SEL, NSString *, NSArray *, id, id, BOOL, BOOL, id, NSError **))method_getImplementation(method);
	IMP replacement = imp_implementationWithBlock(^BOOL(id selfObj, NSString *sql, NSArray *fieldKeys,
													   id dbconn, id table, BOOL transactionSet,
													   BOOL returnsResults, id binaryBindings,
													   NSError **error) {
		PSRun *run = gRun;
		if (run != nil && run.recordSql && sql.length > 0) {
			[run emitEvent:@"sql" fields:@{ @"sql": sql }];
		}
		return original(selfObj, selector, sql, fieldKeys, dbconn, table, transactionSet,
						returnsResults, binaryBindings, error);
	});
	method_setImplementation(method, replacement);
}

static void PSInstallRefreshExecuteSwizzle(Class operationClass) {
	SEL selector = @selector(execute);
	Method method = class_getInstanceMethod(operationClass, selector);
	if (method == NULL) return;
	void (*original)(id, SEL) = (void (*)(id, SEL))method_getImplementation(method);
	IMP replacement = imp_implementationWithBlock(^(id selfObj) {
		MADOperation *operation = (MADOperation *)selfObj;
		PSRun *run = gRun;
		PSOpState *state = PSStateForOperation(operation);
		NSMutableDictionary *threadDictionary = [NSThread currentThread].threadDictionary;
		id previous = threadDictionary[PSThreadOpStateKey];
		if (state != nil) {
			threadDictionary[PSThreadOpStateKey] = state;
			if (state.document == nil) {
				id document = nil;
				@try { document = [operation valueForKey:@"document"]; } @catch (__unused NSException *exception) { }
				if (document != nil &&
					[document conformsToProtocol:@protocol(MADDocumentDataProtocol)]) {
					state.document = document;
					state.publicationBefore = PSPublicationSnapshot(document);
					state.cacheBefore = PSCacheSnapshotForDocument(document);
				}
			}
		}
		if (run != nil) {
			[run emitEvent:@"operation-execute-enter" fields:@{
				@"alias": state.alias ?: @"",
				@"kind": state.kind ?: @"",
				@"operationClass": NSStringFromClass([selfObj class]) ?: @""
			}];
		}
		original(selfObj, selector);
		if (run != nil) {
			[run emitEvent:@"operation-execute-exit" fields:@{
				@"alias": state.alias ?: @"",
				@"kind": state.kind ?: @"",
				@"cancelled": @(operation.isCancelled)
			}];
		}
		if (previous != nil) threadDictionary[PSThreadOpStateKey] = previous;
		else [threadDictionary removeObjectForKey:PSThreadOpStateKey];
	});
	method_setImplementation(method, replacement);
}

static void PSInstallCommitHookSwizzle(Class operationClass) {
	SEL selector = NSSelectorFromString(@"commitStagedPublicationWithError:");
	Method method = class_getInstanceMethod(operationClass, selector);
	if (method == NULL) return;
	BOOL (*original)(id, SEL, NSError **) = (BOOL (*)(id, SEL, NSError **))method_getImplementation(method);
	IMP replacement = imp_implementationWithBlock(^BOOL(id selfObj, NSError **error) {
		PSRun *run = gRun;
		PSOpState *state = PSStateForOperation((MADOperation *)selfObj);
		if (run != nil && state != nil) {
			[run emitEvent:@"commit-decision-enter" fields:@{ @"alias": state.alias ?: @"" }];
			PSWaitAtGate(run, state, @"publish-before-commit", 0, @"", nil);
		}
		BOOL ok = original(selfObj, selector, error);
		if (run != nil && state != nil) {
			[run emitEvent:@"commit-decision-exit" fields:@{ @"alias": state.alias ?: @"", @"success": @(ok) }];
		}
		return ok;
	});
	method_setImplementation(method, replacement);
}

static void PSInstallPublishSelectorsSwizzle(void) {
	SEL commitSelector = @selector(writePublishedColumnMapData:toURL:error:);
	Method commitMethod = class_getInstanceMethod([MADHeadlessDocument class], commitSelector);
	if (commitMethod != NULL) {
		BOOL (*original)(id, SEL, NSData *, NSURL *, NSError **) =
			(BOOL (*)(id, SEL, NSData *, NSURL *, NSError **))method_getImplementation(commitMethod);
		IMP replacement = imp_implementationWithBlock(^BOOL(id docObj, NSData *data, NSURL *url, NSError **error) {
			PSRun *run = gRun;
			PSOpState *state = PSThreadOpState();
			if (state == nil) state = PSStateForDocument(docObj);
			if (run != nil && state != nil) {
				[run emitEvent:@"publish-commit-enter" fields:@{
					@"alias": state.alias ?: @"",
					@"file": url.lastPathComponent ?: @""
				}];
				PSWaitAtGate(run, state, @"publish-commit-inside", 0, @"", nil);
				if (state.failCommit) {
					[run emitEvent:@"publish-commit-fail-injected" fields:@{ @"alias": state.alias ?: @"" }];
					if (error != NULL) {
						*error = PSHarnessError(@"Injected publication commit failure (harness control)");
					}
					return NO;
				}
			}
			BOOL ok = original(docObj, commitSelector, data, url, error);
			if (run != nil && state != nil) {
				[run emitEvent:@"publish-commit-exit" fields:@{
					@"alias": state.alias ?: @"",
					@"success": @(ok)
				}];
				if (ok) PSWaitAtGate(run, state, @"publish-commit-after-write", 0, @"", nil);
			}
			return ok;
		});
		method_setImplementation(commitMethod, replacement);
	}

	SEL publishSelector = @selector(publishPendingResult:installingNodeResults:refreshTelemetry:error:);
	Method publishMethod = class_getInstanceMethod([MADHeadlessDocument class], publishSelector);
	if (publishMethod != NULL) {
		BOOL (*original)(id, SEL, MADDataResult *, NSDictionary *, MADRefreshTelemetry *, NSError **) =
			(BOOL (*)(id, SEL, MADDataResult *, NSDictionary *, MADRefreshTelemetry *, NSError **))
				method_getImplementation(publishMethod);
		IMP replacement = imp_implementationWithBlock(^BOOL(id docObj, MADDataResult *pending,
														   NSDictionary *nodeResults,
														   MADRefreshTelemetry *telemetry,
														   NSError **error) {
			PSRun *run = gRun;
			PSOpState *state = PSThreadOpState();
			if (state == nil) state = PSStateForDocument(docObj);
			if (run != nil && state != nil) {
				[run emitEvent:@"publish-enter" fields:@{
					@"alias": state.alias ?: @"",
					@"pendingGeneration": pending.identifier ?: @"",
					@"nodeResultCount": @(nodeResults.count),
					@"hasNodeResults": @(nodeResults != nil),
					@"telemetryGeneration": telemetry.generationIdentifier ?: @""
				}];
				PSWaitAtGate(run, state, @"publish-in-document", 0, @"", nil);
				if (state.failPublish) {
					[run emitEvent:@"publish-fail-injected" fields:@{
						@"alias": state.alias ?: @"",
						@"documentAlias": state.documentAlias ?: @""
					}];
					if (error != NULL) {
						*error = PSHarnessError(@"Injected publication failure (harness control)");
					}
					return NO;
				}
			}
			BOOL ok = original(docObj, publishSelector, pending, nodeResults, telemetry, error);
			if (run != nil && state != nil) {
				[run emitEvent:@"publish-returned" fields:@{
					@"alias": state.alias ?: @"",
					@"pendingGeneration": pending.identifier ?: @"",
					@"success": @(ok)
				}];
				if (ok) PSWaitAtGate(run, state, @"publish-after", 0, @"", nil);
			}
			return ok;
		});
		method_setImplementation(publishMethod, replacement);
	}
}

static void PSInstallSwizzles(void) {
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		PSInstallExecuteSwizzle([MADDatabaseMySQL class], @"MySQL");
		PSInstallExecuteSwizzle([MADDatabasePostgres class], @"PostgreSQL");
		PSInstallExecuteSwizzle([MADDatabaseSqlite3 class], @"SQLite");
		PSInstallExecuteSwizzle([MADDatabaseSQLServer class], @"SQLServer");
		PSInstallComposerSqlRecorder();
		PSInstallRefreshExecuteSwizzle([MADOperationRefresh class]);
		PSInstallRefreshExecuteSwizzle([MADOperationRefreshComposed class]);
		PSInstallCommitHookSwizzle([MADOperationRefresh class]);
		PSInstallCommitHookSwizzle([MADOperationRefreshComposed class]);
		PSInstallPublishSelectorsSwizzle();
	});
}

static void PSInstallLeafSwizzle(void) {
	SEL selector = @selector(refreshLeafNode:credentials:cacheDirectory:);
	Method method = class_getInstanceMethod([MADOperationRefreshComposed class], selector);
	if (method == NULL) return;
	id (*original)(id, SEL, id, MADCredential *, NSURL *) =
		(id (*)(id, SEL, id, MADCredential *, NSURL *))method_getImplementation(method);
	IMP replacement = imp_implementationWithBlock(^id(MADOperationRefreshComposed *selfObj, id plan,
													  MADCredential *credentials, NSURL *cacheDirectory) {
		PSRun *run = gRun;
		PSOpState *state = objc_getAssociatedObject(selfObj, &PSOperationStateKey);
		if (run == nil || state == nil) {
			return original(selfObj, selector, plan, credentials, cacheDirectory);
		}
		int64_t nodeId = [[plan valueForKey:@"identifier"] longLongValue];
		NSString *nodeName = [plan valueForKey:@"name"];
		if (nodeName == nil) nodeName = @"";
		NSString *connectionString = @"";
		NSString *driverName = @"";
		@try {
			id database = [plan valueForKey:@"database"];
			id connection = [database valueForKey:@"databaseConnection"];
			id value = [connection valueForKey:@"connectionString"];
			if ([value isKindOfClass:[NSString class]]) connectionString = value;
			driverName = NSStringFromClass([database class]) ?: @"";
		} @catch (__unused NSException *exception) {
		}
		MADCredential *expected = state.credentialsByQueryIdentifier[@(nodeId)];
		if (expected == nil) expected = state.credentialsByConnectionString[connectionString];
		if (expected == nil) expected = state.fallbackCredential;
		PSLeafContext *leaf = [[PSLeafContext alloc] init];
		leaf.state = state;
		leaf.nodeId = nodeId;
		leaf.nodeName = nodeName;
		leaf.connectionString = connectionString;
		leaf.expectedPrincipal = expected.username ?: @"";
		leaf.driverName = driverName;
		NSMutableDictionary *threadDictionary = [NSThread currentThread].threadDictionary;
		id previous = threadDictionary[PSThreadLeafContextKey];
		threadDictionary[PSThreadLeafContextKey] = leaf;
		[run emitEvent:@"leaf-start" fields:@{ @"alias": state.alias,
											   @"nodeId": @(nodeId),
											   @"nodeName": nodeName,
											   @"driver": driverName,
											   @"expectedPrincipal": leaf.expectedPrincipal,
											   @"connectionString": connectionString }];
		PSWaitAtGate(run, state, @"leaf-start", nodeId, nodeName, nodeName);
		PSWaitAtGate(run, state, @"credential", nodeId, nodeName, nodeName);
		id result = nil;
		@try {
			result = original(selfObj, selector, plan, credentials, cacheDirectory);
		} @finally {
			if (previous != nil) threadDictionary[PSThreadLeafContextKey] = previous;
			else [threadDictionary removeObjectForKey:PSThreadLeafContextKey];
		}
		MADDataResult *dataResult = [result isKindOfClass:[MADDataResult class]] ? result : nil;
		NSMutableDictionary *endFields = [NSMutableDictionary dictionaryWithDictionary:@{
			@"alias": state.alias,
			@"nodeId": @(nodeId),
			@"nodeName": nodeName,
			@"success": @(dataResult != nil),
		}];
		if (dataResult != nil) {
			endFields[@"rows"] = @(dataResult.numberOfRows);
			endFields[@"generation"] = dataResult.identifier ?: @"";
			endFields[@"rowDatabase"] = dataResult.rowDatabaseURL.lastPathComponent ?: @"";
			endFields[@"columnMap"] = dataResult.columnMapURL.lastPathComponent ?: @"";
		}
		[run emitEvent:@"leaf-fetch-return" fields:endFields];
		PSWaitAtGate(run, state, @"leaf-end", nodeId, nodeName, nodeName);
		[run emitEvent:@"leaf-end" fields:endFields];
		return result;
	});
	method_setImplementation(method, replacement);
}

#pragma mark - Scenario parsing

static MADCredential *PSCredentialFromJSON(id object) {
	if (![object isKindOfClass:[NSDictionary class]]) return nil;
	id username = object[@"username"];
	id password = object[@"password"];
	if (![username isKindOfClass:[NSString class]] || ![password isKindOfClass:[NSString class]]) return nil;
	@synchronized (PSSensitiveTokens()) {
		if (((NSString *)password).length > 0) [PSSensitiveTokens() addObject:password];
	}
	return [[MADCredential alloc] initWithUsername:username andPassword:password];
}

static NSString *PSStripIdentifierQuotes(NSString *identifier) {
	return [[[[identifier stringByReplacingOccurrencesOfString:@"\"" withString:@""]
			  stringByReplacingOccurrencesOfString:@"[" withString:@""]
			 stringByReplacingOccurrencesOfString:@"]" withString:@""]
			stringByReplacingOccurrencesOfString:@"`" withString:@""];
}

static NSString *PSResolveSourceColumnKey(MADReportExportSource *source, NSString *expected) {
	NSArray<NSString *> *keys = source.columnKeys ?: @[];
	NSMutableArray<NSString *> *matches = [NSMutableArray array];
	for (NSString *key in keys) {
		NSString *name = [source columnName:key] ?: key;
		NSString *normalized = PSStripIdentifierQuotes(name);
		NSString *bare = normalized.pathExtension.length > 0 ? normalized.pathExtension : normalized;
		NSString *keyNormalized = PSStripIdentifierQuotes(key);
		NSString *keyBare = keyNormalized.pathExtension.length > 0 ? keyNormalized.pathExtension : keyNormalized;
		if ([name isEqualToString:expected] || [bare isEqualToString:expected] ||
			[key isEqualToString:expected] || [keyBare isEqualToString:expected] ||
			[normalized hasSuffix:[@"." stringByAppendingString:expected]]) {
			[matches addObject:key];
		}
	}
	if (matches.count == 0) return nil;
	NSArray *unique = [[NSSet setWithArray:matches] allObjects];
	return unique.count == 1 ? unique.firstObject : nil;
}

static BOOL PSWriteStreamingRows(MADReportExportSource *source, NSArray *requestedColumns,
								 NSString *path, NSString **outError, NSUInteger *outRows,
								 unsigned long long *outBytes) {
	if (source == nil || path.length == 0) {
		if (outError != NULL) *outError = @"missing source or path";
		return NO;
	}
	NSMutableArray<NSString *> *sourceKeys = [NSMutableArray array];
	NSMutableArray<NSString *> *names = [NSMutableArray array];
	NSMutableArray<NSString *> *types = [NSMutableArray array];
	for (id requested in requestedColumns) {
		if (![requested isKindOfClass:[NSString class]]) continue;
		NSString *sourceKey = PSResolveSourceColumnKey(source, requested);
		if (sourceKey == nil) {
			if (outError != NULL) *outError = [NSString stringWithFormat:@"column '%@' not found in [%@]",
				requested, [(source.columnKeys ?: @[]) componentsJoinedByString:@", "]];
			return NO;
		}
		[sourceKeys addObject:sourceKey];
		[names addObject:requested];
		[types addObject:[source columnType:sourceKey] ?: @"String"];
	}
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *directory = path.stringByDeletingLastPathComponent;
	if (directory.length > 0) {
		[fm createDirectoryAtPath:directory withIntermediateDirectories:YES
					   attributes:@{ NSFilePosixPermissions: @(0700) } error:NULL];
	}
	if (![fm createFileAtPath:path contents:nil attributes:@{ NSFilePosixPermissions: @(0600) }]) {
		if (outError != NULL) *outError = @"could not create stream file";
		return NO;
	}
	NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
	if (handle == nil) {
		if (outError != NULL) *outError = @"could not open stream file";
		return NO;
	}
	NSMutableArray *headerColumns = [NSMutableArray array];
	for (NSUInteger i = 0; i < names.count; i++) {
		[headerColumns addObject:@{ @"name": names[i], @"type": types[i] }];
	}
	NSMutableData *buffer = [NSMutableData data];
	NSData *headerData = [NSJSONSerialization dataWithJSONObject:@{ @"columns": headerColumns }
														 options:0 error:NULL];
	if (headerData != nil) {
		[buffer appendData:headerData];
		[buffer appendBytes:"\n" length:1];
	}
	NSUInteger rowCount = 0;
	NSEnumerator<NSDictionary<NSString *, id> *> *enumerator = [source rowEnumerator];
	for (NSDictionary *row in enumerator) {
		@autoreleasepool {
			NSMutableArray *values = [NSMutableArray arrayWithCapacity:sourceKeys.count];
			for (NSUInteger i = 0; i < sourceKeys.count; i++) {
				NSString *key = sourceKeys[i];
				id raw = row[key];
				if (raw == nil || raw == [NSNull null]) {
					[values addObject:[NSNull null]];
					continue;
				}
				NSString *string = [source stringForValue:raw columnKey:key];
				if (string == nil) string = @"";
				NSString *type = types[i];
				if ([type isEqualToString:@"Integer"]) {
					[values addObject:@([string longLongValue])];
				} else if ([type isEqualToString:@"Boolean"] || [type isEqualToString:@"Bit"]) {
					[values addObject:@([string boolValue])];
				} else {
					[values addObject:string];
				}
			}
			NSData *line = [NSJSONSerialization dataWithJSONObject:values options:0 error:NULL];
			if (line == nil) continue;
			[buffer appendData:line];
			[buffer appendBytes:"\n" length:1];
			rowCount++;
			if (buffer.length >= 512 * 1024) {
				@try { [handle writeData:buffer]; } @catch (__unused NSException *exception) {
					[handle closeFile];
					if (outError != NULL) *outError = @"stream write failed";
					return NO;
				}
				[buffer setLength:0];
			}
		}
	}
	if (buffer.length > 0) {
		@try { [handle writeData:buffer]; } @catch (__unused NSException *exception) {
			[handle closeFile];
			if (outError != NULL) *outError = @"stream write failed";
			return NO;
		}
	}
	[handle closeFile];
	NSDictionary *attributes = [fm attributesOfItemAtPath:path error:NULL];
	if (outRows != NULL) *outRows = rowCount;
	if (outBytes != NULL) *outBytes = attributes ? [attributes fileSize] : 0;
	return YES;
}

static void PSDumpResultRows(MADReportExportSource *source, NSString *path) {
	if (path.length == 0 || source == nil) return;
	NSArray<NSString *> *columnKeys = source.columnKeys ?: @[];
	NSMutableArray *columns = [NSMutableArray arrayWithCapacity:columnKeys.count];
	NSMutableDictionary<NSString *, NSString *> *types = [NSMutableDictionary dictionary];
	for (NSString *key in columnKeys) {
		NSString *type = [source columnType:key] ?: @"String";
		types[key] = type;
		[columns addObject:@{ @"key": key,
							  @"name": [source columnName:key] ?: key,
							  @"type": type }];
	}
	NSMutableArray *rows = [NSMutableArray arrayWithCapacity:source.numberOfRows];
	NSEnumerator<NSDictionary<NSString *, id> *> *enumerator = [source rowEnumerator];
	for (NSDictionary *row in enumerator) {
		@autoreleasepool {
			NSMutableArray *values = [NSMutableArray arrayWithCapacity:columnKeys.count];
			for (NSString *key in columnKeys) {
				id raw = row[key];
				if (raw == nil || raw == [NSNull null]) {
					[values addObject:[NSNull null]];
					continue;
				}
				NSString *string = [source stringForValue:raw columnKey:key];
				if (string == nil) string = @"";
				NSString *type = types[key];
				if ([type isEqualToString:@"Integer"]) {
					[values addObject:@([string longLongValue])];
				} else if ([type isEqualToString:@"Boolean"] || [type isEqualToString:@"Bit"]) {
					[values addObject:@([string boolValue])];
				} else {
					[values addObject:string];
				}
			}
			[rows addObject:values];
		}
	}
	NSDictionary *payload = @{ @"columns": columns, @"rows": rows, @"rowCount": @(source.numberOfRows) };
	NSData *data = [NSJSONSerialization dataWithJSONObject:PSSanitizeJSON(payload) options:0 error:NULL];
	if (data != nil) {
		[[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:@{ NSFilePosixPermissions: @(0600) }];
		[data writeToFile:path options:NSDataWritingAtomic error:NULL];
	}
}

static NSString *PSSafeFilename(NSString *text) {
	NSMutableString *out = [NSMutableString string];
	for (NSUInteger i = 0; i < text.length; i++) {
		unichar c = [text characterAtIndex:i];
		if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '-' || c == '_') {
			[out appendFormat:@"%C", c];
		} else {
			[out appendString:@"-"];
		}
	}
	return out.length > 0 ? out : @"node";
}

static RptqQuery *PSFindQueryNamed(id<MADDocumentDataProtocol> document, NSString *name) {
	if (document == nil || name.length == 0) return nil;
	RptqDocument *model = document.activeDocumentModel;
	if ([model.rootQuery.name isEqualToString:name]) return model.rootQuery;
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query.name isEqualToString:name]) return query;
		}
	}
	return nil;
}

static NSArray *PSRunConfiguredExports(PSRun *run, PSOpState *state, id<MADDocumentDataProtocol> document) {
	if (document == nil || ![state.configuration[@"exports"] isKindOfClass:[NSArray class]]) return @[];
	NSMutableArray *results = [NSMutableArray array];
	for (NSDictionary *request in state.configuration[@"exports"]) {
		if (![request isKindOfClass:[NSDictionary class]]) continue;
		NSString *format = [request[@"format"] isKindOfClass:[NSString class]] ? request[@"format"] : @"";
		NSString *path = [request[@"path"] isKindOfClass:[NSString class]] ? request[@"path"] : @"";
		NSString *queryName = [request[@"query"] isKindOfClass:[NSString class]] ? request[@"query"] : nil;
		NSMutableDictionary *entry = [NSMutableDictionary dictionary];
		entry[@"format"] = format;
		entry[@"query"] = queryName ?: [NSNull null];
		entry[@"path"] = path;
		Class exporterClass = nil;
		if ([format isEqualToString:@"csv"]) exporterClass = [MADReportExporterCSV class];
		else if ([format isEqualToString:@"json"]) exporterClass = [MADReportExporterJSON class];
		RptqQuery *query = nil;
		if (queryName.length > 0) {
			query = PSFindQueryNamed(document, queryName);
			if (query == nil) {
				entry[@"success"] = @NO;
				entry[@"error"] = [NSString stringWithFormat:@"query '%@' not found", queryName];
				[results addObject:entry];
				continue;
			}
			if (query == document.activeDocumentModel.rootQuery) query = nil;
		}
		if (exporterClass == nil || path.length == 0) {
			entry[@"success"] = @NO;
			entry[@"error"] = @"unsupported export control";
			[results addObject:entry];
			continue;
		}
		NSError *exportError = nil;
		BOOL ok = NO;
		@autoreleasepool {
			id<MADReportExporting> exporter = [[exporterClass alloc] init];
			@try {
				if ([exporter respondsToSelector:@selector(exportDocument:query:toURL:options:error:)]) {
					ok = [exporter exportDocument:document query:query
											 toURL:[NSURL fileURLWithPath:path]
										   options:MADReportExportOptionsNone error:&exportError];
				}
			} @catch (NSException *exception) {
				exportError = PSHarnessError(exception.reason ?: @"export exception");
			}
		}
		entry[@"success"] = @(ok);
		if (exportError != nil) entry[@"error"] = exportError.localizedDescription ?: @"export failed";
		if (ok) {
			NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
			entry[@"bytes"] = attributes ? @([attributes fileSize]) : @0;
		}
		[results addObject:entry];
	}
	return results;
}

static void PSFinishOperation(PSRun *run, PSOpState *state) {
	if (state.finished) return;
	MADOperation *op = state.operation;
	id<MADDocumentDataProtocol> document = state.document;
	BOOL isCLI = [state.kind isEqualToString:@"cli"];
	if (isCLI) {
		state.success = (state.cliExitCode == 0);
		if (!state.success) {
			state.errorRecords = @[ @{ @"domain": @"PSHarnessCLI", @"code": @(state.cliExitCode),
									   @"description": [NSString stringWithFormat:@"CLI command exited %ld", (long)state.cliExitCode] } ];
		} else {
			state.errorRecords = @[];
		}
	} else {
		state.success = op != nil && op.errors.count == 0 && !op.isCancelled;
		state.errorRecords = PSErrorRecords(op.errors);
	}
	state.publicationAfter = document != nil ? PSPublicationSnapshot(document) : @{};
	state.cacheAfter = document != nil ? PSCacheSnapshotForDocument(document) : @{};

	NSArray<NSString *> *executed = @[];
	if ([op respondsToSelector:@selector(executedNodeNames)]) {
		executed = [op valueForKey:@"executedNodeNames"] ?: @[];
	} else if (document != nil && [state.kind isEqualToString:@"ordinary"]) {
		for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
			RptqQuery *mainQuery = database.hasQueries.anyObject;
			if (mainQuery.name.length > 0) {
				executed = @[ mainQuery.name ];
				break;
			}
		}
	}
	NSMutableDictionary *fields = [NSMutableDictionary dictionary];
	fields[@"alias"] = state.alias;
	fields[@"documentAlias"] = state.documentAlias;
	state.visibleDocumentAlias = run.visibleDocumentAlias;
	fields[@"visibleDocumentAlias"] = run.visibleDocumentAlias ?: [NSNull null];
	if (run.visibleDocumentAlias.length > 0 &&
		run.documents[run.visibleDocumentAlias].document != nil) {
		NSDictionary *visibleSnapshot = PSPublicationSnapshot(run.documents[run.visibleDocumentAlias].document);
		state.visibleGeneration = visibleSnapshot[@"generation"] ?: [NSNull null];
		state.visibleHasResult = visibleSnapshot[@"hasResult"] ?: @NO;
		state.visibleNodeResultCount = visibleSnapshot[@"nodeResultCount"] ?: @0;
		fields[@"visibleGeneration"] = state.visibleGeneration;
		fields[@"visibleHasResult"] = state.visibleHasResult;
		fields[@"visibleNodeResultCount"] = state.visibleNodeResultCount;
	}
	fields[@"kind"] = state.kind ?: @"composed";
	fields[@"success"] = @(state.success);
	BOOL cancelled = op != nil ? op.isCancelled : NO;
	if (isCLI && !state.success) cancelled = NO;
	fields[@"cancelled"] = @(cancelled);
	fields[@"executedNodeNames"] = executed;
	fields[@"publicationBefore"] = state.publicationBefore ?: @{};
	fields[@"publicationAfter"] = state.publicationAfter ?: @{};
	fields[@"cacheBefore"] = state.cacheBefore ?: @{};
	fields[@"cacheAfter"] = state.cacheAfter ?: @{};
	if (isCLI) fields[@"cliExitCode"] = @(state.cliExitCode);
	NSInteger cancellationErrors = 0;
	for (NSDictionary *record in state.errorRecords) {
		if ([record[@"domain"] isEqualToString:@"com.everydayapps.operation.refresh"] &&
			[record[@"code"] isEqual:@6]) {
			cancellationErrors++;
		}
	}
	fields[@"cancellationErrorCount"] = @(cancellationErrors);
	if (!state.success || state.errorRecords.count > 0) {
		fields[@"errors"] = state.errorRecords;
		if (state.errorRecords.count > 0) fields[@"primaryError"] = state.errorRecords.firstObject;
	}
	if (op != nil) {
		if ([op respondsToSelector:@selector(cancelledBeforeCommit)]) {
			fields[@"cancelledBeforeCommit"] = @([[op valueForKey:@"cancelledBeforeCommit"] boolValue]);
		}
		if ([op respondsToSelector:@selector(lateCancellationIgnored)]) {
			fields[@"lateCancellationIgnored"] = @([[op valueForKey:@"lateCancellationIgnored"] boolValue]);
		}
		if ([op respondsToSelector:@selector(cleanupErrors)]) {
			NSArray *cleanup = [op valueForKey:@"cleanupErrors"] ?: @[];
			fields[@"cleanupErrors"] = PSErrorRecords(cleanup);
		}
		if ([op respondsToSelector:@selector(publishedTelemetry)]) {
			MADRefreshTelemetry *telemetry = [op valueForKey:@"publishedTelemetry"];
			if (telemetry != nil) fields[@"publishedTelemetry"] = PSTelemetrySnapshot(telemetry);
		}
		if ([op respondsToSelector:@selector(stagedResult)]) {
			MADDataResult *staged = [op valueForKey:@"stagedResult"];
			if (staged.identifier.length > 0) fields[@"stagedResultGeneration"] = staged.identifier;
		}
	}
	NSInteger finishObserverCount = 0;
	NSInteger cancelCalls = 0;
	@synchronized (state) {
		finishObserverCount = [state.runtime[@"finishObserverCount"] integerValue];
		cancelCalls = [state.runtime[@"cancelCalls"] integerValue];
	}
	fields[@"finishObserverCount"] = @(finishObserverCount);
	fields[@"cancelCalls"] = @(cancelCalls);

	NSMutableDictionary *stats = nil;
	if (state.statsEnabled && state.success && document != nil) {
		@try {
			// Drain the transient export source before finalizing this operation:
			// its durable generation pin is released when the source deallocates,
			// so later observer snapshots see only settled publication files.
			@autoreleasepool {
				NSError *sourceError = nil;
				MADReportExportSource *source = [MADReportExportSource sourceWithDocument:document error:&sourceError];
				if (source != nil) {
					if (state.rowsPath.length > 0) {
						PSDumpResultRows(source, state.rowsPath);
						fields[@"rowsPath"] = state.rowsPath;
					}
					NSDictionary *rootStats = PSResultStatistics(source);
					stats = [rootStats mutableCopy];
					state.rootStats = stats;
					fields[@"rootStats"] = stats;
				} else if (sourceError != nil) {
					state.statsError = sourceError.localizedDescription ?: @"source unavailable";
					fields[@"statsError"] = state.statsError;
				}
			}
		} @catch (NSException *exception) {
			state.statsError = exception.reason ?: @"stats exception";
			fields[@"statsError"] = state.statsError;
		}
		@try {
			NSDictionary *nodeResults = PSNodeResultsSnapshot(document);
			state.nodeResultsSnapshot = nodeResults;
			fields[@"nodeResults"] = nodeResults;
		} @catch (NSException *exception) {
			fields[@"nodeResultsError"] = exception.reason ?: @"node results exception";
		}
		if (state.nodeRowsDir.length > 0) {
			NSMutableDictionary *nodeRows = [NSMutableDictionary dictionary];
			for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
				for (RptqQuery *query in database.hasQueries) {
					if (state.dumpNodeNames != nil &&
						![state.dumpNodeNames containsObject:query.name ?: @""]) continue;
					@autoreleasepool {
						NSError *nodeError = nil;
						MADReportExportSource *nodeSource = [MADReportExportSource
							sourceWithDocument:document query:query error:&nodeError];
						if (nodeSource != nil) {
							NSString *file = [NSString stringWithFormat:@"%@-%lld.json",
								PSSafeFilename(query.name ?: @"node"), (long long)query.identifier];
							NSString *path = [state.nodeRowsDir stringByAppendingPathComponent:file];
							PSDumpResultRows(nodeSource, path);
							nodeRows[query.name ?: file] = @{ @"id": @(query.identifier),
														 @"path": path,
														 @"rows": @(nodeSource.numberOfRows),
														 @"generation": nodeSource.result.identifier ?: @"" };
						}
					}
				}
			}
			state.nodeRowsSnapshot = nodeRows;
			fields[@"nodeRows"] = nodeRows;
		}
	}
	if (state.success && document != nil) {
		@try {
			NSArray *exports = PSRunConfiguredExports(run, state, document);
			state.exportResults = exports;
			if (exports.count > 0) fields[@"exports"] = exports;
		} @catch (NSException *exception) {
			fields[@"exportsError"] = exception.reason ?: @"export exception";
		}
	}
	if (state.success && document != nil &&
		[state.configuration[@"streamNodeRows"] isKindOfClass:[NSArray class]]) {
		NSMutableDictionary *streamed = [NSMutableDictionary dictionary];
		for (NSDictionary *request in state.configuration[@"streamNodeRows"]) {
			if (![request isKindOfClass:[NSDictionary class]]) continue;
			NSString *queryName = [request[@"query"] isKindOfClass:[NSString class]] ? request[@"query"] : nil;
			NSString *path = [request[@"path"] isKindOfClass:[NSString class]] ? request[@"path"] : nil;
			NSArray *columns = [request[@"columns"] isKindOfClass:[NSArray class]] ? request[@"columns"] : @[];
			RptqQuery *query = PSFindQueryNamed(document, queryName);
			NSMutableDictionary *record = [NSMutableDictionary dictionary];
			record[@"query"] = queryName ?: @"";
			record[@"path"] = path ?: @"";
			if (query == nil || path.length == 0) {
				record[@"success"] = @NO;
				record[@"error"] = query == nil ? @"query not found" : @"missing path";
				streamed[queryName ?: @"?"] = record;
				continue;
			}
			@autoreleasepool {
				NSError *sourceError = nil;
				MADReportExportSource *source = nil;
				if (query == document.activeDocumentModel.rootQuery) {
					source = [MADReportExportSource sourceWithDocument:document error:&sourceError];
				} else {
					source = [MADReportExportSource sourceWithDocument:document query:query error:&sourceError];
				}
				if (source == nil) {
					record[@"success"] = @NO;
					record[@"error"] = sourceError.localizedDescription ?: @"node source unavailable";
					streamed[queryName ?: @"?"] = record;
				} else {
					NSString *streamError = nil;
					NSUInteger rows = 0;
					unsigned long long bytes = 0;
					BOOL ok = PSWriteStreamingRows(source, columns, path, &streamError, &rows, &bytes);
					record[@"success"] = @(ok);
					record[@"rows"] = @(rows);
					record[@"bytes"] = @(bytes);
					record[@"generation"] = source.result.identifier ?: @"";
					if (!ok && streamError.length > 0) record[@"error"] = streamError;
					streamed[queryName ?: @"?"] = record;
				}
			}
		}
		state.streamedNodeRows = streamed;
		fields[@"streamNodeRows"] = streamed;
	}
	[run emitEvent:@"operation-end" fields:fields];
	state.finished = YES;
}

static void PSStartCLICommand(PSRun *run, PSOpState *state) {
	NSArray<NSString *> *arguments = state.cliArguments ?: @[];
	NSDictionary<NSString *, NSString *> *environment = state.cliEnvironment ?: @{};
	state.started = YES;
	[run emitEvent:@"operation-start" fields:@{ @"alias": state.alias, @"kind": state.kind ?: @"cli" }];
	__weak PSRun *weakRun = run;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		for (NSString *key in environment) {
			const char *name = key.UTF8String;
			const char *value = [environment[key] isKindOfClass:[NSString class]] ? [environment[key] UTF8String] : "";
			if (name != NULL) setenv(name, value ?: "", 1);
		}
		NSMutableDictionary *threadDictionary = [NSThread currentThread].threadDictionary;
		id previous = threadDictionary[PSThreadOpStateKey];
		threadDictionary[PSThreadOpStateKey] = state;
		NSInteger code = MADCLIMain(arguments);
		if (previous != nil) threadDictionary[PSThreadOpStateKey] = previous;
		else [threadDictionary removeObjectForKey:PSThreadOpStateKey];
		@synchronized (state) {
			state.cliExitCode = code;
			state.cliDone = YES;
		}
		PSRun *strongRun = weakRun;
		if (strongRun != nil) {
			[strongRun emitEvent:@"cli-command-end" fields:@{ @"alias": state.alias ?: @"", @"exitCode": @(code) }];
			[strongRun.condition lock];
			[strongRun.condition broadcast];
			[strongRun.condition unlock];
		}
	});
}

static void PSStartOperation(PSRun *run, PSOpState *state, NSMutableDictionary *result,
							 MADOperationQueue *queue) {
	if (state.started) return;
	if ([state.kind isEqualToString:@"cli"]) {
		PSStartCLICommand(run, state);
		return;
	}
	state.started = YES;
	PSDocumentState *docState = run.documents[state.documentAlias];
	if ([state.configuration[@"visibleDocument"] boolValue]) {
		NSString *previousVisible = run.visibleDocumentAlias;
		run.visibleDocumentAlias = state.documentAlias;
		[run emitEvent:@"document-switch" fields:@{
			@"alias": state.alias,
			@"from": previousVisible ?: [NSNull null],
			@"to": state.documentAlias ?: @""
		}];
	}
	if ([state.kind isEqualToString:@"auto"]) {
		state.kind = (docState.document != nil &&
					  [MADOperationRefresh documentUsesComposedRefresh:docState.document])
			? @"composed" : @"ordinary";
	}
	[run emitEvent:@"operation-start" fields:@{ @"alias": state.alias, @"documentAlias": state.documentAlias,
											   @"kind": state.kind ?: @"composed" }];
	if (docState == nil || docState.document == nil) {
		state.finished = YES;
		state.success = NO;
		state.errorRecords = @[ @{ @"domain": @"PSHarness", @"code": @1,
								   @"description": PSSanitizeString(docState.openError.localizedDescription ?: @"document could not be opened") } ];
		state.publicationAfter = @{};
		[run emitEvent:@"operation-end" fields:@{ @"alias": state.alias, @"documentAlias": state.documentAlias,
												  @"success": @NO, @"cancelled": @NO, @"errors": state.errorRecords,
												  @"publicationBefore": state.publicationBefore ?: @{},
												  @"publicationAfter": @{} }];
		[result setObject:@{ @"started": @YES, @"finished": @YES, @"success": @NO,
							 @"errors": state.errorRecords } forKey:state.alias];
		[run releaseWaitersForAlias:state.alias];
		return;
	}
	id<MADDocumentDataProtocol> document = docState.document;
	state.document = document;
	state.publicationBefore = PSPublicationSnapshot(document);
	state.cacheBefore = PSCacheSnapshotForDocument(document);
	if (!state.identityEnabled) state.identityEnabled = run.identityEnabled;
	MADOperation *operation = nil;
	if ([state.kind isEqualToString:@"ordinary"]) {
		MADOperationRefreshInitializeMainDataTable *initTable =
			[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument:document];
		MADOperationRefreshInitialize *initialize =
			[[MADOperationRefreshInitialize alloc] initWithDocument:document];
		[initialize addDependency:initTable];
		MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument:document];
		[refresh addDependency:initTable];
		[refresh addDependency:initialize];
		refresh.name = [NSString stringWithFormat:@"payroll-lab-harness-%@", state.alias];
		operation = refresh;
		state.auxiliaryOperations = [NSMutableArray arrayWithObjects:initTable, initialize, nil];
		MADCredential *held = state.fallbackCredential;
		if (held == nil && state.credentialsByQueryIdentifier.count > 0) {
			held = state.credentialsByQueryIdentifier.allValues.firstObject;
		}
		if (held == nil && state.credentialsByConnectionString.count > 0) {
			held = state.credentialsByConnectionString.allValues.firstObject;
		}
		if (held != nil) {
			PSHarnessCredentialsOperation *holder = [[PSHarnessCredentialsOperation alloc] init];
			holder.heldCredential = held;
			[refresh addDependency:holder];
			[state.auxiliaryOperations addObject:holder];
			[queue addOperation:holder];
		}
		[queue addOperation:initTable];
		[queue addOperation:initialize];
	} else {
		MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument:document];
		refresh.name = [NSString stringWithFormat:@"payroll-lab-harness-%@", state.alias];
		refresh.credentialsByQueryIdentifier = state.credentialsByQueryIdentifier;
		refresh.credentialsByConnectionString = state.credentialsByConnectionString;
		operation = refresh;
	}
	objc_setAssociatedObject(operation, &PSOperationStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	state.operation = operation;
	PSFinishObserver *observer = [[PSFinishObserver alloc] init];
	observer.run = run;
	observer.state = state;
	state.finishObserver = observer;
	[operation addObserver:observer];
	if (state.cancelBeforeStart) {
		[operation cancel];
		[state.auxiliaryOperations makeObjectsPerformSelector:@selector(cancel)];
	}
	[queue addOperation:operation];
}

int main(int argc, const char *argv[]) {
	@autoreleasepool {
		if (argc != 2) {
			fprintf(stderr, "usage: mad-payroll-lab-harness SCENARIO.json\n");
			return 2;
		}
		NSString *scenarioPath = [NSString stringWithUTF8String:argv[1]];
		NSData *scenarioData = [NSData dataWithContentsOfFile:scenarioPath options:0 error:NULL];
		if (scenarioData == nil) {
			fprintf(stderr, "harness: cannot read scenario file\n");
			return 2;
		}
		id parsed = nil;
		@try {
			parsed = [NSJSONSerialization JSONObjectWithData:scenarioData options:0 error:NULL];
		} @catch (__unused NSException *exception) {
			parsed = nil;
		}
		if (![parsed isKindOfClass:[NSDictionary class]]) {
			fprintf(stderr, "harness: scenario is not a JSON object\n");
			return 2;
		}
		NSDictionary *scenario = parsed;
		PSRun *run = [[PSRun alloc] init];
		gRun = run;
		run.scenario = scenario;
		run.runId = [scenario[@"runId"] isKindOfClass:[NSString class]] ? scenario[@"runId"] : [[NSUUID UUID] UUIDString];
		run.identityEnabled = [scenario[@"identity"] boolValue];
		run.recordSql = [scenario[@"recordSql"] boolValue];
		run.watchdogSeconds = scenario[@"watchdogSeconds"] != nil ? [scenario[@"watchdogSeconds"] doubleValue] : 90.0;
		run.startedAt = [NSProcessInfo processInfo].systemUptime;
		run.documents = [NSMutableDictionary dictionary];
		run.operations = [NSMutableDictionary dictionary];
		run.operationOrder = [NSMutableArray array];
		run.condition = [[NSCondition alloc] init];
		run.eventLogLock = [[NSLock alloc] init];
		run.eventHistory = [NSMutableArray array];
		run.triggers = [NSMutableArray array];
		run.triggerFired = [NSMutableArray array];
		if ([scenario[@"triggers"] isKindOfClass:[NSArray class]]) {
			for (id entry in scenario[@"triggers"]) {
				if ([entry isKindOfClass:[NSDictionary class]]) [run.triggers addObject:entry];
			}
		}
		for (NSUInteger i = 0; i < run.triggers.count; i++) [run.triggerFired addObject:@NO];
		run.controllerQueue = dispatch_queue_create("com.everydayapps.payroll-lab.harness.controller",
													DISPATCH_QUEUE_SERIAL);

		NSString *eventsPath = scenario[@"eventsPath"];
		if ([eventsPath isKindOfClass:[NSString class]] && eventsPath.length > 0) {
			[[NSFileManager defaultManager] createFileAtPath:eventsPath contents:nil attributes:@{ NSFilePosixPermissions: @(0600) }];
			run.eventsHandle = [NSFileHandle fileHandleForWritingAtPath:eventsPath];
		}
		NSString *outputPath = scenario[@"outputPath"];
		if (![outputPath isKindOfClass:[NSString class]] || outputPath.length == 0) {
			fprintf(stderr, "harness: scenario has no outputPath\n");
			return 2;
		}

		PSInstallSwizzles();
		PSInstallLeafSwizzle();
		[run emitEvent:@"run-start" fields:@{ @"identityEnabled": @(run.identityEnabled) }];

		// Open every configured document once up front.  Each handle keeps its own
		// cache directory (a temporary session directory) so runs never share a
		// publication by accident.
		NSDictionary *documentConfig = [scenario[@"documents"] isKindOfClass:[NSDictionary class]] ? scenario[@"documents"] : @{};
		for (NSString *alias in documentConfig) {
			NSDictionary *config = [documentConfig[alias] isKindOfClass:[NSDictionary class]] ? documentConfig[alias] : @{};
			PSDocumentState *docState = [[PSDocumentState alloc] init];
			docState.alias = alias;
			docState.path = [config[@"path"] isKindOfClass:[NSString class]] ? config[@"path"] : @"";
			docState.cacheDirectoryPath = [config[@"cacheDirectory"] isKindOfClass:[NSString class]] ? config[@"cacheDirectory"] : @"";
			run.documents[alias] = docState;
			if (docState.path.length == 0) {
				docState.openError = PSHarnessError(@"Document configuration has no path.");
			} else {
				NSURL *documentURL = [NSURL fileURLWithPath:docState.path];
				NSError *openError = nil;
				MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL:documentURL error:&openError];
				if (document == nil) {
					docState.openError = openError ?: PSHarnessError(@"Could not open document.");
				} else {
					docState.document = document;
					objc_setAssociatedObject(document, &PSDocumentStateKey, docState, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
					if (docState.cacheDirectoryPath.length > 0) {
						NSURL *cacheURL = [NSURL fileURLWithPath:docState.cacheDirectoryPath isDirectory:YES];
						[[NSFileManager defaultManager] createDirectoryAtURL:cacheURL
												 withIntermediateDirectories:YES
																  attributes:@{ NSFilePosixPermissions: @(0700) }
																	   error:NULL];
						[(id<MADDocumentSessionCacheConfiguration>)document setSessionCacheDirectory:cacheURL];
					}
					NSString *transportMode = [config[@"transportMode"] isKindOfClass:[NSString class]] ? config[@"transportMode"] : nil;
					if (transportMode.length > 0) {
						for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
							if (database.databaseDriverTypeEnum == MADDatabaseTypeSqlite3) continue;
							for (RptqQuery *query in database.hasQueries) {
								if ([query isComposing]) continue;
								[(id<MADDocumentTransportConfiguration>)document
									setTransportConfiguration:@{ @"mode": transportMode }
										forQueryIdentifier:query.identifier];
							}
						}
					}
				}
			}
			[run emitEvent:@"document-open" fields:@{ @"documentAlias": alias,
													  @"path": docState.path,
													  @"success": @(docState.document != nil),
													  @"error": docState.openError.localizedDescription ?: @"" }];
		}

		NSArray *operationConfigs = [scenario[@"operations"] isKindOfClass:[NSArray class]] ? scenario[@"operations"] : @[];
		for (NSDictionary *config in operationConfigs) {
			if (![config isKindOfClass:[NSDictionary class]]) continue;
			PSOpState *state = [[PSOpState alloc] init];
			state.alias = [config[@"alias"] isKindOfClass:[NSString class]] ? config[@"alias"] : [[NSUUID UUID] UUIDString];
			state.documentAlias = [config[@"documentAlias"] isKindOfClass:[NSString class]] ? config[@"documentAlias"] : @"";
			state.configuration = config;
			state.afterAlias = [config[@"after"] isKindOfClass:[NSString class]] ? config[@"after"] : nil;
			state.startOnEvent = [config[@"startOnEvent"] isKindOfClass:[NSDictionary class]] ? config[@"startOnEvent"] : nil;
			state.kind = [config[@"kind"] isKindOfClass:[NSString class]] ? config[@"kind"] : @"auto";
			if ([state.kind isEqualToString:@"single"]) state.kind = @"ordinary";
			state.hold = [config[@"hold"] isKindOfClass:[NSDictionary class]] ? config[@"hold"] : nil;
			state.gates = PSGatesFromConfiguration(config);
			state.cancelBeforeStart = [config[@"cancelBeforeStart"] boolValue];
			state.failPublish = [config[@"failPublish"] boolValue];
			state.failCommit = [config[@"failCommit"] boolValue];
			state.statsEnabled = config[@"stats"] != nil ? [config[@"stats"] boolValue] : YES;
			state.rowsPath = [config[@"rowsPath"] isKindOfClass:[NSString class]] ? config[@"rowsPath"] : nil;
			state.nodeRowsDir = [config[@"nodeRowsDir"] isKindOfClass:[NSString class]] ? config[@"nodeRowsDir"] : nil;
			state.dumpNodeNames = [config[@"dumpNodeNames"] isKindOfClass:[NSArray class]] ? config[@"dumpNodeNames"] : nil;
			state.runtime = [NSMutableDictionary dictionary];
			if ([config[@"cliArguments"] isKindOfClass:[NSArray class]]) {
				NSMutableArray<NSString *> *arguments = [NSMutableArray array];
				for (id argument in config[@"cliArguments"]) {
					if ([argument isKindOfClass:[NSString class]]) [arguments addObject:argument];
				}
				state.cliArguments = arguments;
			}
			if ([config[@"cliEnvironment"] isKindOfClass:[NSDictionary class]]) {
				NSMutableDictionary<NSString *, NSString *> *environment = [NSMutableDictionary dictionary];
				for (id key in config[@"cliEnvironment"]) {
					id value = config[@"cliEnvironment"][key];
					if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]]) {
						environment[key] = value;
					}
				}
				state.cliEnvironment = environment;
			}
			if (config[@"identity"] != nil) state.identityEnabled = [config[@"identity"] boolValue];
			NSMutableDictionary<NSNumber *, MADCredential *> *byQueryId = [NSMutableDictionary dictionary];
			NSDictionary *queryCredentials = [config[@"credentialsByQueryIdentifier"] isKindOfClass:[NSDictionary class]] ? config[@"credentialsByQueryIdentifier"] : @{};
			for (NSString *key in queryCredentials) {
				MADCredential *credential = PSCredentialFromJSON(queryCredentials[key]);
				if (credential != nil) byQueryId[@([key longLongValue])] = credential;
			}
			state.credentialsByQueryIdentifier = byQueryId.count > 0 ? byQueryId : nil;
			NSMutableDictionary<NSString *, MADCredential *> *byConnection = [NSMutableDictionary dictionary];
			NSDictionary *connectionCredentials = [config[@"credentialsByConnectionString"] isKindOfClass:[NSDictionary class]] ? config[@"credentialsByConnectionString"] : @{};
			for (NSString *key in connectionCredentials) {
				MADCredential *credential = PSCredentialFromJSON(connectionCredentials[key]);
				if (credential != nil) byConnection[key] = credential;
			}
			state.credentialsByConnectionString = byConnection.count > 0 ? byConnection : nil;
			if (config[@"fallbackCredential"] != nil) {
				state.fallbackCredential = PSCredentialFromJSON(config[@"fallbackCredential"]);
			}
			run.operations[state.alias] = state;
			[run.operationOrder addObject:state];
		}

		MADOperationQueue *queue = [[MADOperationQueue alloc] init];
		NSInteger requestedConcurrency = scenario[@"queueConcurrency"] != nil
			? [scenario[@"queueConcurrency"] integerValue] : 0;
		queue.maxConcurrentOperationCount = requestedConcurrency > 0
			? requestedConcurrency : MAX((NSInteger)run.operationOrder.count, 1);

		NSMutableDictionary *operationResults = [NSMutableDictionary dictionary];
		double deadline = run.startedAt + MAX(run.watchdogSeconds, 1.0);

		// The main thread services the run loop (the engine uses the main queue in
		// places) and polls completion; gates run on operation threads.
		while (YES) {
			BOOL allFinished = YES;
			for (PSOpState *state in run.operationOrder) {
				if (!state.started) {
					NSString *after = state.afterAlias;
					BOOL ready = YES;
					if (after.length > 0) {
						PSOpState *prior = run.operations[after];
						ready = (prior == nil || prior.finished);
					}
					if (ready && state.startOnEvent != nil) {
						ready = [run hasEventMatching:state.startOnEvent];
					}
					if (ready) {
						PSStartOperation(run, state, operationResults, queue);
					} else {
						allFinished = NO;
					}
				}
				if (state.started && !state.finished) {
					allFinished = NO;
					if ([state.kind isEqualToString:@"cli"]) {
						BOOL done = NO;
						@synchronized (state) { done = state.cliDone; }
						if (done) {
							PSFinishOperation(run, state);
							[run releaseWaitersForAlias:state.alias];
						}
					} else {
						MADOperation *operation = state.operation;
						if (operation == nil || operation.isFinished) {
							PSFinishOperation(run, state);
							[run releaseWaitersForAlias:state.alias];
						}
					}
				}
				if (!state.finished) allFinished = NO;
			}
			if (allFinished) break;
			if ([NSProcessInfo processInfo].systemUptime > deadline) {
				run.timedOut = YES;
				[run.condition lock];
				[run.condition broadcast];
				[run.condition unlock];
				break;
			}
			@autoreleasepool {
				[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
										 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
			}
		}

		// Give any straggler operations a short turn to finish after timeout, and
		// make sure waiters are released so the process can exit cleanly.
		if (run.timedOut) {
			[run.condition lock];
			for (PSOpState *state in run.operationOrder) state.released = YES;
			[run.condition broadcast];
			[run.condition unlock];
		}

		NSMutableDictionary *operations = [NSMutableDictionary dictionary];
		for (PSOpState *state in run.operationOrder) {
			NSMutableDictionary *entry = [NSMutableDictionary dictionary];
			entry[@"alias"] = state.alias;
			entry[@"documentAlias"] = state.documentAlias;
			entry[@"started"] = @(state.started);
			entry[@"finished"] = @(state.finished);
			if (state.finished) {
				MADOperation *op = state.operation;
				entry[@"kind"] = state.kind ?: @"composed";
				entry[@"success"] = @(state.success);
				BOOL cancelled = op != nil ? op.isCancelled : NO;
				if ([state.kind isEqualToString:@"cli"] && !state.success) cancelled = NO;
				entry[@"cancelled"] = @(cancelled);
				entry[@"errors"] = state.errorRecords ?: @[];
				NSArray *executed = @[];
				if ([op respondsToSelector:@selector(executedNodeNames)]) {
					executed = [op valueForKey:@"executedNodeNames"] ?: @[];
				}
				entry[@"executedNodeNames"] = executed;
				entry[@"publicationBefore"] = state.publicationBefore ?: @{};
				entry[@"publicationAfter"] = state.publicationAfter ?: @{};
				if (state.visibleDocumentAlias != nil) {
					entry[@"visibleDocumentAlias"] = state.visibleDocumentAlias;
					entry[@"visibleGeneration"] = state.visibleGeneration ?: [NSNull null];
					entry[@"visibleHasResult"] = state.visibleHasResult ?: @NO;
					entry[@"visibleNodeResultCount"] = state.visibleNodeResultCount ?: @0;
				}
				entry[@"cacheBefore"] = state.cacheBefore ?: @{};
				entry[@"cacheAfter"] = state.cacheAfter ?: @{};
				entry[@"finishObserverCount"] = state.runtime[@"finishObserverCount"] ?: @0;
				entry[@"cancelCalls"] = state.runtime[@"cancelCalls"] ?: @0;
				if (op != nil && [op respondsToSelector:@selector(cancelledBeforeCommit)]) {
					entry[@"cancelledBeforeCommit"] = @([[op valueForKey:@"cancelledBeforeCommit"] boolValue]);
				}
				if (op != nil && [op respondsToSelector:@selector(lateCancellationIgnored)]) {
					entry[@"lateCancellationIgnored"] = @([[op valueForKey:@"lateCancellationIgnored"] boolValue]);
				}
				if (op != nil && [op respondsToSelector:@selector(cleanupErrors)]) {
					entry[@"cleanupErrors"] = PSErrorRecords([op valueForKey:@"cleanupErrors"] ?: @[]);
				}
				if (op != nil && [op respondsToSelector:@selector(publishedTelemetry)]) {
					MADRefreshTelemetry *telemetry = [op valueForKey:@"publishedTelemetry"];
					if (telemetry != nil) entry[@"publishedTelemetry"] = PSTelemetrySnapshot(telemetry);
				}
				NSInteger cancellationErrors = 0;
				for (NSDictionary *record in state.errorRecords ?: @[]) {
					if ([record[@"domain"] isEqualToString:@"com.everydayapps.operation.refresh"] &&
						[record[@"code"] isEqual:@6]) cancellationErrors++;
				}
				entry[@"cancellationErrorCount"] = @(cancellationErrors);
				if ([state.kind isEqualToString:@"cli"]) entry[@"cliExitCode"] = @(state.cliExitCode);
				if (state.rootStats != nil) entry[@"rootStats"] = state.rootStats;
				if (state.nodeResultsSnapshot != nil) entry[@"nodeResults"] = state.nodeResultsSnapshot;
				if (state.nodeRowsSnapshot != nil) entry[@"nodeRows"] = state.nodeRowsSnapshot;
				if (state.streamedNodeRows != nil) entry[@"streamNodeRows"] = state.streamedNodeRows;
				if (state.exportResults != nil) entry[@"exports"] = state.exportResults;
				if (state.statsError.length > 0) entry[@"statsError"] = state.statsError;
			}
			operations[state.alias] = entry;
		}

		// The event log carries the full statistics; the result file carries the
		// same operation summaries so a caller never has to scrape the log.
		NSMutableDictionary *output = [NSMutableDictionary dictionary];
		output[@"runId"] = run.runId;
		output[@"status"] = run.timedOut ? @"timeout" : @"ok";
		output[@"durationSeconds"] = @([NSProcessInfo processInfo].systemUptime - run.startedAt);
		output[@"eventsPath"] = eventsPath ?: @"";
		output[@"operations"] = operations;

		[run emitEvent:@"run-end" fields:@{ @"status": output[@"status"], @"durationSeconds": output[@"durationSeconds"],
											@"timedOut": @(run.timedOut) }];
		[run.eventsHandle synchronizeFile];
		[run.eventsHandle closeFile];
		run.eventsHandle = nil;

		NSData *outputData = [NSJSONSerialization dataWithJSONObject:PSSanitizeJSON(output) options:NSJSONWritingPrettyPrinted error:NULL];
		if (outputData == nil || ![outputData writeToFile:outputPath options:NSDataWritingAtomic error:NULL]) {
			fprintf(stderr, "harness: could not write output\n");
			return 2;
		}
		return run.timedOut ? 1 : 0;
	}
}
