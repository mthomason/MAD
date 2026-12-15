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
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseType.h>

#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADDataTableVirtual.h>

#import <MADMySQL/MADDatabaseMySQL.h>
#import <MADPostgres/MADDatabasePostgres.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADTdsClient/MADDatabaseSQLServer.h>
#import <MADTds/sybdb.h>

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

#pragma mark - Per-operation state

@class PSRun;

@interface PSOpState : NSObject
@property (nonatomic, copy) NSString *alias;
@property (nonatomic, copy) NSString *documentAlias;
@property (nonatomic, strong) NSDictionary *configuration;
@property (nonatomic, copy) NSString *afterAlias;
@property (nonatomic, strong) NSDictionary *hold;
@property (nonatomic, strong) NSDictionary<NSNumber *, MADCredential *> *credentialsByQueryIdentifier;
@property (nonatomic, strong) NSDictionary<NSString *, MADCredential *> *credentialsByConnectionString;
@property (nonatomic, strong) MADCredential *fallbackCredential;
@property (nonatomic, assign) BOOL cancelBeforeStart;
@property (nonatomic, assign) BOOL failPublish;
@property (nonatomic, assign) BOOL statsEnabled;
@property (nonatomic, assign) BOOL identityEnabled;
@property (nonatomic, assign) BOOL recordSql;
@property (nonatomic, weak) id<MADDocumentDataProtocol> document;
@property (nonatomic, strong) MADOperationRefreshComposed *operation;
@property (nonatomic, strong) NSDictionary *publicationBefore;
@property (nonatomic, strong) NSDictionary *publicationAfter;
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
@property (nonatomic, strong) NSDictionary *scenario;
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSDocumentState *> *documents;
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSOpState *> *operations;
@property (nonatomic, strong) NSMutableArray<PSOpState *> *operationOrder;
@property (nonatomic, strong) NSCondition *condition;
@property (nonatomic, strong) NSLock *eventLock;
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

@implementation PSRun

- (void)emitEvent:(NSString *)event fields:(NSDictionary *)fields {
	if (self.eventsHandle == nil) return;
	NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:fields ?: @{}];
	payload[@"event"] = event;
	payload[@"ts"] = PSMonotonicNow();
	payload[@"runId"] = self.runId ?: @"";
	id clean = PSSanitizeJSON(payload);
	NSData *data = nil;
	@try {
		data = [NSJSONSerialization dataWithJSONObject:clean options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		data = nil;
	}
	if (data == nil) return;
	[self.eventLock lock];
	@try {
		[self.eventsHandle writeData:data];
		[self.eventsHandle writeData:[NSData dataWithBytes:"\n" length:1]];
	} @catch (__unused NSException *exception) {
		// An observation write must not alter the operation being observed.
	}
	[self.eventLock unlock];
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
	}
	if (changed) [self.condition broadcast];
	[self.condition unlock];
}

@end

#pragma mark - Document snapshot and result statistics

static NSDictionary *PSPublicationSnapshot(id<MADDocumentDataProtocol> document) {
	MADDataResult *current = document.currentResult;
	NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
	snapshot[@"generation"] = current.identifier ?: [NSNull null];
	snapshot[@"rootRows"] = @(current.numberOfRows);
	snapshot[@"hasResult"] = @(current != nil);
	snapshot[@"pending"] = @(document.pendingResult != nil);
	snapshot[@"didRefresh"] = @(document.didRefresh);
	snapshot[@"nodeResultCount"] = @(document.nodeResults.count);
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

#pragma mark - Gates and credential context

static void PSWaitAtGate(PSRun *run, PSOpState *state, NSString *point,
						  int64_t nodeId, NSString *nodeName, NSString *source) {
	if (state == nil || state.hold == nil) return;
	NSString *holdPoint = state.hold[@"point"];
	if (![holdPoint isKindOfClass:[NSString class]] || ![holdPoint isEqualToString:point]) return;
	id matchQueryId = state.hold[@"queryId"];
	if (matchQueryId != nil && [matchQueryId longLongValue] != nodeId) return;
	NSString *matchSource = state.hold[@"source"];
	if ([matchSource isKindOfClass:[NSString class]] && matchSource.length > 0) {
		if (nodeName.length == 0 || [nodeName rangeOfString:matchSource options:NSCaseInsensitiveSearch].location == NSNotFound) {
			return;
		}
	}
	if (state.gateFired) return;
	state.gateFired = YES;
	[run emitEvent:@"gate-enter" fields:@{ @"alias": state.alias, @"point": point,
										   @"nodeId": @(nodeId), @"nodeName": nodeName ?: @"",
										   @"source": source ?: @"" }];
	if ([state.hold[@"cancelWhileHeld"] boolValue]) {
		[state.operation cancel];
		state.cancelledByGate = YES;
		[run emitEvent:@"cancel-called" fields:@{ @"alias": state.alias, @"point": point,
												  @"nodeId": @(nodeId), @"nodeName": nodeName ?: @"" }];
	}
	NSString *releaseAfter = state.hold[@"releaseAfter"];
	double holdMs = [state.hold[@"holdMilliseconds"] doubleValue] / 1000.0;
	if ([releaseAfter isKindOfClass:[NSString class]] && releaseAfter.length > 0) {
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(run.watchdogSeconds, 1.0)];
		[run.condition lock];
		while (!state.released && !run.timedOut && [deadline timeIntervalSinceNow] > 0) {
			[run.condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
		}
		[run.condition unlock];
	}
	NSString *releaseFile = state.hold[@"releaseFile"];
	if ([releaseFile isKindOfClass:[NSString class]] && releaseFile.length > 0) {
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(run.watchdogSeconds, 1.0)];
		while (![[NSFileManager defaultManager] fileExistsAtPath:releaseFile] &&
			   !run.timedOut && [deadline timeIntervalSinceNow] > 0) {
			[run.condition lock];
			[run.condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
			[run.condition unlock];
		}
	}
	if (holdMs > 0) {
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:holdMs];
		while ([deadline timeIntervalSinceNow] > 0 && !run.timedOut) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.02, [deadline timeIntervalSinceNow])]];
		}
	}
	[run emitEvent:@"gate-exit" fields:@{ @"alias": state.alias, @"point": point,
										  @"nodeId": @(nodeId), @"nodeName": nodeName ?: @"" }];
}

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
	if (leaf == nil || state == nil) {
		NSMutableDictionary *unattributed = [NSMutableDictionary dictionaryWithDictionary:@{
			@"driver": kind ?: @"", @"connectionString": PSConnectionStringOf(selfObj) ?: @"" }];
		if (run.recordSql && sql.length > 0) unattributed[@"sql"] = sql;
		[run emitEvent:@"execute-unattributed" fields:unattributed];
		return original(selfObj, selector, sql, fieldKeys, dbconn, table, error);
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
	// Deterministic in-flight cancellation: the operation's executeSQL is
	// already running when the operation is cancelled on another thread.  A
	// SQLite leaf's cancellation monitor interrupts the running VDBE.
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

static void PSInstallSwizzles(void) {
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		PSInstallExecuteSwizzle([MADDatabaseMySQL class], @"MySQL");
		PSInstallExecuteSwizzle([MADDatabasePostgres class], @"PostgreSQL");
		PSInstallExecuteSwizzle([MADDatabaseSqlite3 class], @"SQLite");
		PSInstallExecuteSwizzle([MADDatabaseSQLServer class], @"SQLServer");
		PSInstallComposerSqlRecorder();

		SEL publishSelector = @selector(publishPendingResultWithError:);
		Method publishMethod = class_getInstanceMethod([MADHeadlessDocument class], publishSelector);
		if (publishMethod != NULL) {
			BOOL (*origPublish)(id, SEL, NSError **) =
				(BOOL (*)(id, SEL, NSError **))method_getImplementation(publishMethod);
			IMP replacement = imp_implementationWithBlock(^BOOL(id docObj, NSError **error) {
				PSDocumentState *docState = objc_getAssociatedObject(docObj, &PSDocumentStateKey);
				PSRun *run = gRun;
				if (docState != nil && run != nil) {
					NSString *alias = nil;
					PSOpState *opState = nil;
					[run.condition lock];
					for (PSOpState *candidate in run.operationOrder) {
						if (!candidate.finished && candidate.document == (id)docObj) {
							alias = candidate.alias;
							opState = candidate;
							break;
						}
					}
					[run.condition unlock];
					if (opState != nil) {
						PSWaitAtGate(run, opState, @"publish", 0, @"", nil);
						if (opState.failPublish) {
							[run emitEvent:@"publish-fail-injected" fields:@{ @"alias": opState.alias,
																			 @"documentAlias": docState.alias }];
							if (error != NULL) {
								*error = PSHarnessError(@"Injected publication failure (harness control)");
							}
							return NO;
						}
					}
					(void)alias;
				}
				return origPublish(docObj, publishSelector, error);
			});
			method_setImplementation(publishMethod, replacement);
		}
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
		if (dataResult != nil) endFields[@"rows"] = @(dataResult.numberOfRows);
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

static void PSFinishOperation(PSRun *run, PSOpState *state) {
	if (state.finished) return;
	state.finished = YES;
	MADOperationRefreshComposed *operation = state.operation;
	state.success = operation.errors.count == 0 && !operation.isCancelled;
	state.errorRecords = PSErrorRecords(operation.errors);
	id<MADDocumentDataProtocol> document = state.document;
	state.publicationAfter = document != nil ? PSPublicationSnapshot(document) : @{};

	MADOperationRefreshComposed *op = operation;
	NSArray<NSString *> *executed = op.executedNodeNames ?: @[];
	NSMutableDictionary *fields = [NSMutableDictionary dictionary];
	fields[@"alias"] = state.alias;
	fields[@"documentAlias"] = state.documentAlias;
	fields[@"success"] = @(state.success);
	fields[@"cancelled"] = @(op.isCancelled);
	fields[@"executedNodeNames"] = executed;
	fields[@"publicationBefore"] = state.publicationBefore ?: @{};
	fields[@"publicationAfter"] = state.publicationAfter ?: @{};
	if (!state.success) {
		fields[@"errors"] = state.errorRecords;
		if (state.errorRecords.count > 0) {
			fields[@"primaryError"] = state.errorRecords.firstObject;
		}
	}
	NSMutableDictionary *stats = nil;
	if (state.statsEnabled && state.success && document != nil) {
		@try {
			NSError *sourceError = nil;
			MADReportExportSource *source = [MADReportExportSource sourceWithDocument:document error:&sourceError];
			if (source != nil) {
				@autoreleasepool {
					if (state.rowsPath.length > 0) {
						PSDumpResultRows(source, state.rowsPath);
						fields[@"rowsPath"] = state.rowsPath;
					}
					NSDictionary *rootStats = PSResultStatistics(source);
					stats = [rootStats mutableCopy];
					state.rootStats = stats;
					fields[@"rootStats"] = stats;
				}
			} else if (sourceError != nil) {
				state.statsError = sourceError.localizedDescription ?: @"source unavailable";
				fields[@"statsError"] = state.statsError;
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
	}
	[run emitEvent:@"operation-end" fields:fields];
}

static void PSStartOperation(PSRun *run, PSOpState *state, NSMutableDictionary *result,
							 MADOperationQueue *queue) {
	if (state.started) return;
	state.started = YES;
	PSDocumentState *docState = run.documents[state.documentAlias];
	[run emitEvent:@"operation-start" fields:@{ @"alias": state.alias, @"documentAlias": state.documentAlias }];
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
	if (!state.identityEnabled) state.identityEnabled = run.identityEnabled;
	MADOperationRefreshComposed *operation = [[MADOperationRefreshComposed alloc] initWithDocument:document];
	operation.name = [NSString stringWithFormat:@"payroll-lab-harness-%@", state.alias];
	operation.credentialsByQueryIdentifier = state.credentialsByQueryIdentifier;
	operation.credentialsByConnectionString = state.credentialsByConnectionString;
	objc_setAssociatedObject(operation, &PSOperationStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	state.operation = operation;
	if (state.cancelBeforeStart) [operation cancel];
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
		run.eventLock = [[NSLock alloc] init];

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
			state.hold = [config[@"hold"] isKindOfClass:[NSDictionary class]] ? config[@"hold"] : nil;
			state.cancelBeforeStart = [config[@"cancelBeforeStart"] boolValue];
			state.failPublish = [config[@"failPublish"] boolValue];
			state.statsEnabled = config[@"stats"] != nil ? [config[@"stats"] boolValue] : YES;
			state.rowsPath = [config[@"rowsPath"] isKindOfClass:[NSString class]] ? config[@"rowsPath"] : nil;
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
		queue.maxConcurrentOperationCount = MAX((NSInteger)run.operationOrder.count, 1);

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
					if (ready) {
						PSStartOperation(run, state, operationResults, queue);
					} else {
						allFinished = NO;
					}
				}
				if (state.started && !state.finished) {
					allFinished = NO;
					MADOperationRefreshComposed *operation = state.operation;
					if (operation == nil || operation.isFinished) {
						PSFinishOperation(run, state);
						[run releaseWaitersForAlias:state.alias];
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
				entry[@"success"] = @(state.success);
				entry[@"cancelled"] = @(state.operation.isCancelled);
				entry[@"errors"] = state.errorRecords ?: @[];
				entry[@"executedNodeNames"] = state.operation.executedNodeNames ?: @[];
				entry[@"publicationBefore"] = state.publicationBefore ?: @{};
				entry[@"publicationAfter"] = state.publicationAfter ?: @{};
				if (state.rootStats != nil) entry[@"rootStats"] = state.rootStats;
				if (state.nodeResultsSnapshot != nil) entry[@"nodeResults"] = state.nodeResultsSnapshot;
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
