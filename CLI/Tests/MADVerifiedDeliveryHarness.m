//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADVerifiedDeliveryHarness.m
//  Test-only compiled entry for R1.0D3B verified-result delivery tests.
//
//  This executable is never part of the shipping `mad` binary.  It provisions
//  synthetic receipt-v3 publication files into an isolated fixture cache using
//  the production owner-private storage helper, opens the production
//  MADVerifiedResult handle from independently supplied evidence in a JSON
//  fixture specification, wraps it in the shared MADVerifiedResultDelivery
//  handoff, and invokes the real CLI parser/handlers/serve session through
//  MADCLIMainWithVerifiedDeliveryProvider.  It also writes a test-only JSON
//  report of handle counters, adapter/snapshot cleanup and open errors.
//

#import <Foundation/Foundation.h>

#import "MADCLIVerifiedDelivery.h"
#import "MADCLIDocument.h"
#import "MADCLIKit.h"
#import "MADCLIParser.h"
#import "MADCLIAuthoringSupport.h"

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqStoreContext.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADSHA256.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADQLError.h>
#import <MAD/MADReceiptV3.h>
#import <MAD/MADReceiptV3Writer.h>
#import "MADReceiptV3WriterInternal.h"
#import <MAD/MADExecutionDefinition.h>
#import <MAD/MADVerifiedResult.h>
#import <MAD/MADVerifiedResultDelivery.h>
#import "MADVerifiedRenderingInternal.h"
#import <MAD/MADReportFormatter.h>
#import <MAD/MADPageOptions.h>
#import <MAD/MADReportPageBuilder.h>
#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqNumericFormat.h>
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"
#import "MADReportLineRepresentation.h"
#import <MADFoundation/MADPrivateStorage.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>
#if defined(__APPLE__)
#import <MAD/MADPrintPageRenderer.h>
#import <MAD/MADReportTextRepresentation.h>
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#endif
#if !defined(_WIN32)
#include <dirent.h>
#endif

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if !defined(_WIN32)
#include <sys/resource.h>
#include <time.h>
#endif
#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#include <psapi.h>
#endif

static NSString * const MADHarnessErrorDomain = @"MADVerifiedDeliveryHarness";
static NSString * const MADHarnessStageKey = @"MADHarnessStage";

static void MADHarnessSleepSeconds(double seconds) {
	if (seconds > 0) [NSThread sleepForTimeInterval:seconds];
}

static double MADHarnessMonotonicSeconds(void) {
#if defined(_WIN32)
	return (double)GetTickCount64() / 1000.0;
#else
	struct timespec now;
	if (clock_gettime(CLOCK_MONOTONIC, &now) == 0) {
		return (double)now.tv_sec + (double)now.tv_nsec / 1000000000.0;
	}
	return [NSProcessInfo processInfo].systemUptime;
#endif
}

static NSString *MADHarnessString(id value) {
	return [value isKindOfClass: [NSString class]] ? (NSString *)value : nil;
}

static NSData * _Nullable MADHarnessHexDecode(NSString *hex) {
	if (![hex isKindOfClass:[NSString class]] || hex.length == 0 || (hex.length % 2) != 0) return nil;
	NSMutableData *data = [NSMutableData dataWithLength:hex.length / 2];
	uint8_t *bytes = data.mutableBytes;
	for (NSUInteger i = 0; i < hex.length; i += 2) {
		unichar hi = [hex characterAtIndex:i];
		unichar lo = [hex characterAtIndex:i + 1];
		int h = (hi >= '0' && hi <= '9') ? (hi - '0') : (hi >= 'a' && hi <= 'f') ? (hi - 'a' + 10)
			: (hi >= 'A' && hi <= 'F') ? (hi - 'A' + 10) : -1;
		int l = (lo >= '0' && lo <= '9') ? (lo - '0') : (lo >= 'a' && lo <= 'f') ? (lo - 'a' + 10)
			: (lo >= 'A' && lo <= 'F') ? (lo - 'A' + 10) : -1;
		if (h < 0 || l < 0) return nil;
		bytes[i / 2] = (uint8_t)((h << 4) | l);
	}
	return data;
}

/// Deterministic test-only HMAC-SHA256 for synthetic source-identity tokens.
/// This is not a product key provider: the caller supplies a fixed synthetic
/// key in the fixture specification.
static NSData *MADHarnessHMACSHA256(NSData *key, NSData *message) {
	uint8_t block[64] = { 0 };
	if (key.length > 64) {
		NSData *hashed = [MADSHA256 digestOfData:key];
		memcpy(block, hashed.bytes, hashed.length);
	} else if (key.length > 0) {
		memcpy(block, key.bytes, key.length);
	}
	uint8_t innerPad[64], outerPad[64];
	for (NSUInteger i = 0; i < 64; i++) {
		innerPad[i] = block[i] ^ 0x36;
		outerPad[i] = block[i] ^ 0x5c;
	}
	MADSHA256 *inner = [[MADSHA256 alloc] init];
	[inner updateWithBytes:innerPad length:64];
	[inner updateWithData:message];
	NSData *innerDigest = [inner finalizeDigest];
	MADSHA256 *outer = [[MADSHA256 alloc] init];
	[outer updateWithBytes:outerPad length:64];
	[outer updateWithData:innerDigest];
	return [outer finalizeDigest];
}

static NSArray<MADReceiptV3Source *> * _Nullable MADHarnessParseSources(NSArray *rawSources, NSError **error) {
	if (![rawSources isKindOfClass:[NSArray class]]) return nil;
	NSMutableArray *built = [NSMutableArray array];
	for (id raw in rawSources) {
		if (![raw isKindOfClass:[NSDictionary class]]) {
			if (error) *error = [NSError errorWithDomain: @"MADVerifiedDeliveryHarness" code: 1 userInfo:@{
				NSLocalizedDescriptionKey: @"Malformed source evidence." }];
			return nil;
		}
		MADReceiptV3Source *source = [[MADReceiptV3Source alloc]
			initWithDriver: MADHarnessString(raw[@"driver"]) ?: @""
			identityScheme: MADHarnessString(raw[@"identityScheme"]) ?: @""
		 identityAlgorithm: MADHarnessString(raw[@"identityAlgorithm"]) ?: @""
			  identityKeyId: MADHarnessString(raw[@"identityKeyId"]) ?: @""
			 identityDigest: MADHarnessString(raw[@"identityDigest"]) ?: @""];
		[built addObject: source];
	}
	return [built copy];
}

static NSArray<MADReceiptV3Source *> * _Nullable MADHarnessDeriveSources(MADExecutionSourceContextSnapshot *snapshot,
																		 NSString *keyId,
																		 NSString *sourceKeyHex,
																		 NSError **error) {
	if (snapshot == nil) return nil;
	NSData *key = MADHarnessHexDecode(sourceKeyHex);
	if (key.length == 0 || keyId.length == 0) return nil;
	NSData *domain = [@"MAD-SOURCE-IDENTITY-V1\n" dataUsingEncoding:NSUTF8StringEncoding];
	NSMutableArray<MADReceiptV3Source *> *sources = [NSMutableArray array];
	for (MADExecutionSourceFact *fact in snapshot.sourceFacts) {
		NSMutableData *message = [NSMutableData dataWithData:domain];
		[message appendData:fact.canonicalDescriptorData];
		NSString *digest = [MADSHA256 hexStringForDigest:MADHarnessHMACSHA256(key, message)];
		MADReceiptV3Source *source = [[MADReceiptV3Source alloc]
			initWithDriver:fact.driverToken
			identityScheme:@"MAD-SOURCE-IDENTITY-V1"
		 identityAlgorithm:@"hmac-sha256"
			  identityKeyId:keyId
			 identityDigest:digest];
		[sources addObject:source];
	}
	(void)error;
	return [sources copy];
}

static NSString *MADHarnessStateToken(MADVerifiedResultStructureState state) {
	switch (state) {
		case MADVerifiedResultStructureStateUnobserved: return @"unobserved";
		case MADVerifiedResultStructureStateValid: return @"valid";
		case MADVerifiedResultStructureStateInvalid: return @"invalid";
		case MADVerifiedResultStructureStateUnavailable: return @"unavailable";
	}
	return @"unobserved";
}

static NSString *MADHarnessContentToken(MADVerifiedResultContentState state) {
	switch (state) {
		case MADVerifiedResultContentStateUnchecked: return @"unchecked";
		case MADVerifiedResultContentStateVerified: return @"verified";
		case MADVerifiedResultContentStateInvalid: return @"invalid";
	}
	return @"unchecked";
}

static NSDictionary *MADHarnessErrorTokens(NSError *error) {
	if (error == nil) return @{};
	NSString *category = nil;
	NSString *reason = nil;
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 6 && [current isKindOfClass: [NSError class]]; depth++) {
		NSDictionary *info = current.userInfo;
		if (category == nil) {
			for (NSString *key in @[ MADVerifiedResultFailureCategoryErrorKey, MADReceiptV3FailureCategoryErrorKey, MADReceiptV3WriterFailureCategoryErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]]) { category = value; break; }
			}
		}
		if (reason == nil) {
			for (NSString *key in @[ MADVerifiedResultReasonErrorKey, MADReceiptV3ReasonErrorKey, MADReceiptV3WriterReasonErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]]) { reason = value; break; }
			}
		}
		id underlying = info[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
	id diagnostic = error.userInfo[MADQLDiagnosticCodeErrorKey];
	NSMutableDictionary *tokens = [NSMutableDictionary dictionary];
	tokens[@"domain"] = error.domain ?: @"";
	tokens[@"code"] = @(error.code);
	if (category != nil) tokens[@"category"] = category;
	if (reason != nil) tokens[@"reason"] = reason;
	if ([diagnostic isKindOfClass: [NSString class]]) tokens[@"diagnostic"] = diagnostic;
	tokens[@"cancelled"] = @(MADCLIVerifiedErrorIsCancellation(error));
	id stage = error.userInfo[MADReceiptV3WriterStageErrorKey];
	if ([stage isKindOfClass: [NSString class]]) tokens[@"stage"] = stage;
	if ([error.userInfo[MADReceiptV3WriterPossiblyCommittedErrorKey] boolValue]) tokens[@"possiblyCommitted"] = @YES;
	return [tokens copy];
}

static uint64_t MADHarnessMaxRSSKiB(void) {
#if defined(_WIN32)
	typedef BOOL (WINAPI *MADHarnessProcessMemoryInfoFn)(HANDLE, PROCESS_MEMORY_COUNTERS *, DWORD);
	HMODULE kernel = GetModuleHandleW(L"kernel32.dll");
	if (kernel != NULL) {
		MADHarnessProcessMemoryInfoFn query = (MADHarnessProcessMemoryInfoFn)GetProcAddress(kernel, "K32GetProcessMemoryInfo");
		if (query != NULL) {
			PROCESS_MEMORY_COUNTERS counters;
			memset(&counters, 0, sizeof(counters));
			counters.cb = sizeof(counters);
			if (query(GetCurrentProcess(), &counters, sizeof(counters))) {
				return (uint64_t)(counters.PeakWorkingSetSize / 1024ULL);
			}
		}
	}
	return 0;
#else
	struct rusage usage;
	if (getrusage(RUSAGE_SELF, &usage) != 0) return 0;
#if defined(__APPLE__)
	return (uint64_t)usage.ru_maxrss / 1024ULL;
#else
	return (uint64_t)usage.ru_maxrss;
#endif
#endif
}

static void MADHarnessWriteJSON(NSString *path, id object) {
	if (path.length == 0 || object == nil) return;
	NSData *data = [NSJSONSerialization dataWithJSONObject: object options: 0 error: NULL];
	if (data == nil) return;
	[data writeToFile: path options: NSDataWritingAtomic error: NULL];
}

#pragma mark - Persistent staging lifecycle session (test-only)

static NSDictionary *MADHarnessStagingDiagnosticsRecord(void);

@interface MADHarnessInterlockRule : NSObject
@property (nonatomic, copy) NSString *stage;
@property (nonatomic, assign) NSInteger after;
@property (nonatomic, copy) NSString *action;
@property (nonatomic, copy, nullable) NSString *file;
@property (nonatomic, assign) double timeout;
@property (nonatomic, assign) BOOL fired;
@end
@implementation MADHarnessInterlockRule
@end

@interface MADHarnessWriterRule : NSObject
@property (nonatomic, copy) NSString *stage;
@property (nonatomic, assign) NSInteger after;
@property (nonatomic, copy) NSString *action;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *stableMapPath;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, assign) double timeout;
@property (nonatomic, assign) BOOL fired;
@end
@implementation MADHarnessWriterRule
@end

@interface MADHarnessProvider : NSObject <MADCLIVerifiedDeliveryProviding, MADReceiptV3WriterProviding, MADCLIReceiptV3WriterAttachmentObserving>
@property (nonatomic, copy) NSDictionary *spec;
@property (nonatomic, copy) NSString *reportPath;
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *openAttempts;
@property (nonatomic, strong) NSMutableArray<MADVerifiedResult *> *reportedHandles;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *deliveryInfo;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *interlockEvents;
@property (nonatomic, strong) NSMutableArray<MADHarnessInterlockRule *> *rules;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *stageCounts;
@property (nonatomic, strong, nullable) MADVerifiedResult *lastHandle;
@property (nonatomic, assign) BOOL deliveryOpenedEarlyReport;
@property (nonatomic, strong) id projectionReport;
@property (nonatomic, strong, nullable) id modeReport;
@property (nonatomic, strong, nullable) NSDictionary *lastFacts;
@property (nonatomic, assign) int exitStatus;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *writerResults;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *captureRecords;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *writerInterlockCounts;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *writerFaultCounts;
@property (nonatomic, strong) NSMutableArray<MADHarnessWriterRule *> *writerInterlocks;
@property (nonatomic, strong) NSMutableArray<MADHarnessWriterRule *> *writerFaults;
@property (nonatomic, strong, nullable) MADReceiptV3WriterConfiguration *writerConfiguration;
@property (nonatomic, copy, nullable) NSDictionary *writerSpec;
@property (nonatomic, assign) BOOL writerSpecConfigured;
@property (nonatomic, assign) BOOL collectAttachedDocuments;
@property (nonatomic, assign) double writerCancelAfterPoll;
@property (nonatomic, assign) NSTimeInterval writerPollStart;
@property (nonatomic, assign) BOOL writerPollStarted;
@property (nonatomic, strong) NSMutableArray *attachedDocuments;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *commitValidatorEvents;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *commitObserverEvents;
- (void)runRecoveryForWriterRule:(MADHarnessWriterRule *)rule event:(NSMutableDictionary *)event;
@end

@implementation MADHarnessProvider {
	_Atomic BOOL _cancelRequested;
	_Atomic BOOL _writerCancelRequested;
}

- (instancetype)init {
	if (self = [super init]) {
		_openAttempts = [NSMutableArray array];
		_reportedHandles = [NSMutableArray array];
		_deliveryInfo = [NSMutableArray array];
		_interlockEvents = [NSMutableArray array];
		_rules = [NSMutableArray array];
		_stageCounts = [NSMutableDictionary dictionary];
		_writerResults = [NSMutableArray array];
		_captureRecords = [NSMutableArray array];
		_writerInterlockCounts = [NSMutableDictionary dictionary];
		_writerFaultCounts = [NSMutableDictionary dictionary];
		_writerInterlocks = [NSMutableArray array];
		_writerFaults = [NSMutableArray array];
		_attachedDocuments = [NSMutableArray array];
		_commitValidatorEvents = [NSMutableArray array];
		_commitObserverEvents = [NSMutableArray array];
		_collectAttachedDocuments = YES;
		atomic_init(&_cancelRequested, NO);
		atomic_init(&_writerCancelRequested, NO);
	}
	return self;
}

#pragma mark - Receipt v3 writer configuration

static NSDictionary *MADHarnessWriterResultRecord(MADReceiptV3WriterResult *result) {
	if (result == nil) return @{};
	NSString *outcome = result.outcome == MADReceiptV3WriterOutcomeCommitted ? @"committed"
		: (result.outcome == MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted ? @"unconfirmed_possibly_committed" : @"failed_before_commit");
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	record[@"outcome"] = outcome;
	record[@"committed"] = @(result.committed);
	record[@"possiblyCommitted"] = @(result.possiblyCommitted);
	record[@"failedBeforeCommit"] = @(result.failedBeforeCommit);
	record[@"publicationId"] = result.publicationId ?: @"";
	record[@"generation"] = result.generation ?: @"";
	record[@"publishedAt"] = result.publishedAt ?: @"";
	record[@"executedAt"] = result.executedAt ?: @"";
	record[@"executionIdentifier"] = result.executionIdentifier ?: @"";
	record[@"metadataSha256"] = result.metadataSha256 ?: @"";
	record[@"previousPublicationId"] = result.previousPublicationId ?: @"";
	record[@"committedManifest"] = result.committedManifest ?: [NSNull null];
	record[@"maintenanceWarnings"] = result.maintenanceWarnings ?: @[];
	record[@"maintenancePending"] = @(result.maintenancePending);
	record[@"cancelled"] = @(result.cancelled);
	record[@"error"] = result.error != nil ? MADHarnessErrorTokens(result.error) : [NSNull null];
	record[@"preparationSeconds"] = @(result.preparationSeconds);
	record[@"lockWaitSeconds"] = @(result.lockWaitSeconds);
	record[@"lockHoldSeconds"] = @(result.lockHoldSeconds);
	record[@"resultBytesDigested"] = @(result.resultBytesDigested);
	return [record copy];
}

static NSDictionary *MADHarnessCaptureRecord(MADReceiptV3CapturedExecution *capture) {
	if (capture == nil) return @{};
	MADExecutionProvenance *provenance = capture.provenance;
	MADExecutionDefinitionSnapshot *definition = provenance.definitionSnapshot;
	MADExecutionSourceContextSnapshot *source = provenance.sourceContextSnapshot;
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	record[@"rootGeneration"] = capture.rootGeneration ?: @"";
	record[@"nodeGenerations"] = capture.nodeGenerationsByQueryIdentifier ?: @{};
	record[@"documentURLPath"] = capture.documentURLPath ?: @"";
	record[@"captureCacheDirectoryPath"] = capture.captureCacheDirectoryPath ?: @"";
	record[@"executionIdentifier"] = provenance.executionIdentifier ?: @"";
	record[@"executedAt"] = provenance.executedAt ?: @"";
	record[@"documentRevisionSha256"] = provenance.documentRevisionSha256 ?: @"";
	record[@"definitionDigest"] = definition.digest ?: @"";
	record[@"sourceContextDigest"] = source != nil ? source.digest : @"";
	record[@"parameterDeclared"] = provenance.parameterDeclared ?: [NSNull null];
	record[@"parameterDeclarationDigest"] = provenance.parameterDeclarationDigest ?: @"";
	MADReceiptV3Fingerprint *fingerprint = provenance.parameterValueFingerprint;
	record[@"parameterValueFingerprint"] = fingerprint != nil ? @{
		@"scheme": fingerprint.scheme ?: @"",
		@"algorithm": fingerprint.algorithm ?: @"",
		@"keyId": fingerprint.keyId ?: @"",
		@"digest": fingerprint.digest ?: @"",
	} : [NSNull null];
	record[@"completeForPublication"] = @(provenance.completeForPublication);
	return [record copy];
}

- (NSInteger)bumpCountForDictionary:(NSMutableDictionary<NSString *, NSNumber *> *)dictionary key:(NSString *)key {
	NSNumber *prior = dictionary[key] ?: @0;
	NSInteger next = prior.integerValue + 1;
	dictionary[key] = @(next);
	return next;
}

- (void)receiptV3WriterDidAttachDocument:(id)document {
	if (document == nil) return;
	if (self.collectAttachedDocuments) {
		@synchronized (self) {
			[self.attachedDocuments addObject:document];
		}
	}
	if (![document isKindOfClass:[MADHeadlessDocument class]]) return;
	MADHeadlessDocument *headless = (MADHeadlessDocument *)document;
	__weak MADHarnessProvider *weakSelf = self;
	headless.publicationCommitValidator = ^BOOL(NSURL *cacheDirectory, NSString * _Nullable definitionFingerprint,
												 NSError * _Nullable __autoreleasing * _Nullable error) {
		MADHarnessProvider *strongSelf = weakSelf;
		if (strongSelf != nil) {
			@synchronized (strongSelf) {
				[strongSelf.commitValidatorEvents addObject:@{
					@"cacheDirectory": cacheDirectory.path ?: @"",
					@"definitionFingerprint": definitionFingerprint ?: @"",
				}];
			}
		}
		if (error != NULL) *error = nil;
		return YES;
	};
	headless.publicationCommitObserver = ^(NSURL *cacheDirectory, NSString *rootGeneration) {
		MADHarnessProvider *strongSelf = weakSelf;
		if (strongSelf != nil) {
			@synchronized (strongSelf) {
				[strongSelf.commitObserverEvents addObject:@{
					@"cacheDirectory": cacheDirectory.path ?: @"",
					@"rootGeneration": rootGeneration ?: @"",
				}];
			}
		}
	};
}

- (void)runRecoveryForWriterRule:(MADHarnessWriterRule *)rule event:(NSMutableDictionary *)event {
	NSString *cachePath = rule.path.length > 0 ? rule.path
		: MADHarnessString(self.captureRecords.lastObject[@"captureCacheDirectoryPath"]);
	NSString *stablePath = rule.stableMapPath.length > 0 ? rule.stableMapPath
		: MADHarnessString([self.writerSpec[@"stableMapURL"] isKindOfClass:[NSString class]] ? self.writerSpec[@"stableMapURL"] : nil);
	if (cachePath.length == 0) {
		event[@"recoveryOK"] = @NO;
		event[@"recoveryError"] = @"missing_cache_directory";
		return;
	}
	NSURL *cacheURL = [NSURL fileURLWithPath:cachePath isDirectory:YES];
	NSURL *stableURL = stablePath.length > 0 ? [NSURL fileURLWithPath:stablePath] : nil;
	NSDictionary *capture = self.captureRecords.lastObject;
	NSString *rootGeneration = MADHarnessString(capture[@"rootGeneration"]);
	NSMutableArray<NSString *> *activeGenerations = [NSMutableArray array];
	if (rootGeneration.length > 0) [activeGenerations addObject:rootGeneration];
	NSDictionary *nodeGenerations = [capture[@"nodeGenerations"] isKindOfClass:[NSDictionary class]]
		? capture[@"nodeGenerations"] : nil;
	for (NSString *key in nodeGenerations) {
		NSString *generation = MADHarnessString(nodeGenerations[key]);
		if (generation.length > 0) [activeGenerations addObject:generation];
	}
	NSString *leasePath = rootGeneration.length > 0
		? [cachePath stringByAppendingPathComponent:[@".mad-stage-" stringByAppendingString:rootGeneration]] : nil;
	event[@"activeLeaseBefore"] = @((BOOL)(leasePath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:leasePath]));
	NSError *error = nil;
	MADReceiptV3RecoveryResult *result = nil;
	BOOL ok = MADReceiptV3WriterRecoverCache(cacheURL, stableURL, nil, nil, nil, &result, &error);
	event[@"recoveryOK"] = @(ok);
	event[@"activeLeaseAfter"] = @((BOOL)(leasePath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:leasePath]));
	BOOL activeFilesAfter = activeGenerations.count > 0;
	for (NSString *generation in activeGenerations) {
		for (NSString *ext in @[@"maddb", @"mdcache"]) {
			NSString *file = [cachePath stringByAppendingPathComponent:[generation stringByAppendingPathExtension:ext]];
			if (![[NSFileManager defaultManager] fileExistsAtPath:file]) activeFilesAfter = NO;
		}
	}
	event[@"activeFilesAfter"] = @(activeFilesAfter);
	event[@"reconciled"] = @(result.reconciled);
	event[@"recoveryWarnings"] = result.warnings ?: @[];
	event[@"recoveryError"] = error != nil ? MADHarnessErrorTokens(error) : [NSNull null];
	if (result.inspection != nil) {
		NSString *state = @"absent";
		switch (result.inspection.state) {
			case MADReceiptV3CachePublicationStateAbsent: state = @"absent"; break;
			case MADReceiptV3CachePublicationStateLegacy: state = @"legacy"; break;
			case MADReceiptV3CachePublicationStateValidV3: state = @"valid_v3"; break;
			case MADReceiptV3CachePublicationStateInvalidModern: state = @"invalid_modern"; break;
		}
		event[@"recoveryInspectionState"] = state;
		event[@"recoveryPublicationId"] = result.inspection.publicationId ?: @"";
		event[@"recoveryGeneration"] = result.inspection.generation ?: @"";
	}
}

- (void)handleWriterInterlock:(NSString *)stage {
	NSInteger count = [self bumpCountForDictionary:self.writerInterlockCounts key:stage];
	for (MADHarnessWriterRule *rule in self.writerInterlocks) {
		if (rule.fired || ![rule.stage isEqualToString:stage] || count != rule.after) continue;
		rule.fired = YES;
		NSMutableDictionary *event = [@{ @"stage": stage, @"action": rule.action ?: @"", @"count": @(count), @"kind": @"writer" } mutableCopy];
		[self.interlockEvents addObject:event];
		if ([rule.action isEqualToString:@"cancel"]) {
			atomic_store(&_writerCancelRequested, YES);
		} else if ([rule.action isEqualToString:@"touch_file"]) {
			if (rule.path.length > 0) {
				[[NSFileManager defaultManager] createFileAtPath:rule.path contents:[NSData data] attributes:nil];
			}
		} else if ([rule.action isEqualToString:@"wait_file"]) {
			if (rule.path.length > 0) {
				double limit = rule.timeout > 0 ? rule.timeout : 30.0;
				NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:limit];
				while (![[NSFileManager defaultManager] fileExistsAtPath:rule.path] &&
					   [deadline timeIntervalSinceNow] > 0) {
					MADHarnessSleepSeconds(0.01);
				}
			}
		} else if ([rule.action isEqualToString:@"sleep"]) {
			double seconds = rule.timeout > 0 ? rule.timeout : 0.1;
			MADHarnessSleepSeconds(seconds);
		} else if ([rule.action isEqualToString:@"kill_self"]) {
			_exit(137);
		} else if ([rule.action isEqualToString:@"run_recovery"]) {
			[self runRecoveryForWriterRule:rule event:event];
		} else if ([rule.action isEqualToString:@"mutate_candidate_row"] || [rule.action isEqualToString:@"delete_candidate_lease"]) {
			NSDictionary *capture = self.captureRecords.lastObject;
			NSString *dir = capture[@"captureCacheDirectoryPath"];
			NSString *generation = capture[@"rootGeneration"];
			BOOL applied = NO;
			if (dir.length > 0 && generation.length > 0) {
				if ([rule.action isEqualToString:@"delete_candidate_lease"]) {
					NSString *lease = [dir stringByAppendingPathComponent:[@".mad-stage-" stringByAppendingString:generation]];
					applied = [[NSFileManager defaultManager] removeItemAtPath:lease error:NULL] ||
						![[NSFileManager defaultManager] fileExistsAtPath:lease];
				} else {
					NSString *row = [dir stringByAppendingPathComponent:[generation stringByAppendingPathExtension:@"maddb"]];
					NSFileHandle *handle = [NSFileHandle fileHandleForUpdatingAtPath:row];
					if (handle != nil) {
						@try {
							[handle seekToFileOffset:100];
							NSData *current = [handle readDataOfLength:1];
							if (current.length == 1) {
								uint8_t changed = ((const uint8_t *)current.bytes)[0] ^ 0xFF;
								[handle seekToFileOffset:100];
								[handle writeData:[NSData dataWithBytes:&changed length:1]];
								applied = YES;
							}
							[handle closeFile];
						} @catch (__unused NSException *exception) {
							@try { [handle closeFile]; } @catch (__unused NSException *ignored) {}
						}
					}
				}
			}
			event[@"applied"] = @(applied);
		}
	}
}

- (BOOL)handleWriterFault:(NSString *)stage error:(NSError **)error {
	NSInteger count = [self bumpCountForDictionary:self.writerFaultCounts key:stage];
	for (MADHarnessWriterRule *rule in self.writerFaults) {
		if (rule.fired || ![rule.stage isEqualToString:stage] || count != rule.after) continue;
		rule.fired = YES;
		NSMutableDictionary *event = [@{ @"stage": stage, @"action": @"fault", @"count": @(count), @"kind": @"writer" } mutableCopy];
		if ([rule.action isEqualToString:@"replace_receipt_with_file"] && rule.path.length > 0) {
			NSData *replacement = [NSData dataWithContentsOfFile:rule.path];
			NSString *directory = MADHarnessString(self.captureRecords.lastObject[@"captureCacheDirectoryPath"]);
			BOOL applied = NO;
			if (replacement != nil && directory.length > 0) {
				NSString *target = [directory stringByAppendingPathComponent:@"generation.json"];
				applied = [replacement writeToFile:target options:NSDataWritingAtomic error:NULL];
			}
			event[@"replacementApplied"] = @(applied);
		}
		[self.interlockEvents addObject:[event copy]];
		if (error) {
			*error = [NSError errorWithDomain:@"MADHarnessWriterFault" code:1 userInfo:@{
				NSLocalizedDescriptionKey: rule.message ?: @"Injected writer fault.",
				MADReceiptV3WriterReasonErrorKey: rule.reason ?: @"injected_fault",
				MADReceiptV3WriterStageErrorKey: stage,
			}];
		}
		return YES;
	}
	return NO;
}

- (BOOL)writerCancellationRequested {
	if (atomic_load(&_writerCancelRequested)) return YES;
	if (self.writerCancelAfterPoll > 0) {
		@synchronized (self) {
			NSTimeInterval now = MADHarnessMonotonicSeconds();
			if (!self.writerPollStarted) {
				self.writerPollStarted = YES;
				self.writerPollStart = now;
			}
			if (now - self.writerPollStart >= self.writerCancelAfterPoll) {
				atomic_store(&_writerCancelRequested, YES);
				return YES;
			}
		}
	}
	return NO;
}

static MADHarnessWriterRule *MADHarnessParseWriterRule(NSDictionary *raw, NSString *pathKey) {
	if (![raw isKindOfClass:[NSDictionary class]]) return nil;
	MADHarnessWriterRule *rule = [[MADHarnessWriterRule alloc] init];
	rule.stage = MADHarnessString(raw[@"stage"]) ?: @"";
	rule.action = MADHarnessString(raw[@"action"]) ?: @"";
	rule.path = MADHarnessString(raw[pathKey]) ?: MADHarnessString(raw[@"path"]);
	rule.stableMapPath = MADHarnessString(raw[@"stableMapURL"]);
	rule.reason = MADHarnessString(raw[@"reason"]);
	rule.message = MADHarnessString(raw[@"message"]);
	rule.after = [raw[@"after"] isKindOfClass:[NSNumber class]] ? [raw[@"after"] integerValue] : 1;
	rule.timeout = [raw[@"timeout"] isKindOfClass:[NSNumber class]] ? [raw[@"timeout"] doubleValue]
		: ([raw[@"seconds"] isKindOfClass:[NSNumber class]] ? [raw[@"seconds"] doubleValue] : 0);
	if (rule.stage.length == 0) return nil;
	return rule;
}

- (void)configureWriterDictionary:(nullable NSDictionary *)writer {
	self.writerConfiguration = nil;
	self.writerSpecConfigured = YES;
	self.writerSpec = [writer isKindOfClass:[NSDictionary class]] ? [writer copy] : nil;
	[self.writerInterlocks removeAllObjects];
	[self.writerFaults removeAllObjects];
	[self.writerInterlockCounts removeAllObjects];
	[self.writerFaultCounts removeAllObjects];
	atomic_store(&_writerCancelRequested, NO);
	self.writerPollStarted = NO;
	self.writerPollStart = 0;
	self.writerCancelAfterPoll = 0;
}

- (nullable MADReceiptV3WriterConfiguration *)receiptV3WriterConfigurationForDocumentAtURL:(NSURL *)documentURL {
	if (self.writerConfiguration != nil) return self.writerConfiguration;
	NSDictionary *writer = self.writerSpecConfigured ? self.writerSpec : self.spec[@"writer"];
	if (![writer isKindOfClass:[NSDictionary class]]) return nil;
	NSString *keyId = MADHarnessString(writer[@"keyId"]);
	NSString *binding = MADHarnessString(writer[@"binding"]);
	NSString *sourceKey = MADHarnessString(writer[@"sourceKey"]);
	if (keyId.length == 0 || binding.length == 0 || sourceKey.length == 0) return nil;
	self.writerSpec = writer;
	for (id raw in [writer[@"interlocks"] isKindOfClass:[NSArray class]] ? writer[@"interlocks"] : @[]) {
		MADHarnessWriterRule *rule = MADHarnessParseWriterRule(raw, @"file");
		if (rule != nil) [self.writerInterlocks addObject:rule];
	}
	for (id raw in [writer[@"faults"] isKindOfClass:[NSArray class]] ? writer[@"faults"] : @[]) {
		MADHarnessWriterRule *rule = MADHarnessParseWriterRule(raw, @"file");
		if (rule != nil) [self.writerFaults addObject:rule];
	}
	if ([writer[@"cancelAfterPollSeconds"] isKindOfClass:[NSNumber class]]) {
		self.writerCancelAfterPoll = [writer[@"cancelAfterPollSeconds"] doubleValue];
	}
	__weak MADHarnessProvider *weakSelf = self;
	MADReceiptV3WriterConfiguration *configuration = [[MADReceiptV3WriterConfiguration alloc]
		initWithExecutionContextKeyId:keyId
			 executionContextBinding:binding
			  sourceIdentityProvider:^NSArray<MADReceiptV3Source *> * (MADExecutionSourceContextSnapshot *sourceContext, NSError * _Nullable __autoreleasing * _Nullable error) {
			return MADHarnessDeriveSources(sourceContext, keyId, sourceKey, error);
		}];
	configuration.interlock = ^(NSString *stage) {
		MADHarnessProvider *strongSelf = weakSelf;
		if (strongSelf != nil) [strongSelf handleWriterInterlock:stage];
	};
	configuration.faultInjector = ^BOOL(NSString *stage, NSError * _Nullable __autoreleasing * _Nullable error) {
		MADHarnessProvider *strongSelf = weakSelf;
		return strongSelf != nil ? [strongSelf handleWriterFault:stage error:error] : NO;
	};
	configuration.cancellation = ^BOOL{
		MADHarnessProvider *strongSelf = weakSelf;
		return strongSelf != nil && [strongSelf writerCancellationRequested];
	};
	configuration.publicationObserver = ^(MADReceiptV3WriterResult *result) {
		MADHarnessProvider *strongSelf = weakSelf;
		if (strongSelf != nil) [strongSelf.writerResults addObject:MADHarnessWriterResultRecord(result)];
	};
	configuration.captureObserver = ^(MADReceiptV3CapturedExecution *capture) {
		MADHarnessProvider *strongSelf = weakSelf;
		if (strongSelf != nil) [strongSelf.captureRecords addObject:MADHarnessCaptureRecord(capture)];
	};
	if ([writer[@"lockTimeout"] isKindOfClass:[NSNumber class]]) {
		configuration.lockTimeout = [writer[@"lockTimeout"] doubleValue];
	}
	self.writerConfiguration = configuration;
	(void)documentURL;
	return configuration;
}

- (void)installInterlocksFromSpec {
	NSArray *rawRules = self.spec[@"interlocks"];
	if (![rawRules isKindOfClass: [NSArray class]]) return;
	for (id raw in rawRules) {
		if (![raw isKindOfClass: [NSDictionary class]]) continue;
		MADHarnessInterlockRule *rule = [[MADHarnessInterlockRule alloc] init];
		rule.stage = MADHarnessString(raw[@"stage"]) ?: @"";
		rule.after = [raw[@"after"] isKindOfClass: [NSNumber class]] ? [raw[@"after"] integerValue] : 1;
		rule.action = MADHarnessString(raw[@"action"]) ?: @"";
		rule.file = MADHarnessString(raw[@"file"]);
		rule.timeout = [raw[@"timeout"] isKindOfClass:[NSNumber class]] ? [raw[@"timeout"] doubleValue] : 60.0;
		if (rule.stage.length == 0 || rule.action.length == 0) continue;
		[self.rules addObject: rule];
	}
	if (self.rules.count == 0) return;
	__weak MADHarnessProvider *weakSelf = self;
	void (^block)(NSString *) = ^(NSString *stage) {
		MADHarnessProvider *strongSelf = weakSelf;
		if (strongSelf == nil || ![stage isKindOfClass: [NSString class]]) return;
		[strongSelf handleInterlockStage: stage];
	};
	MADVerifiedResultSetTestInterlock(block);
	MADVerifiedRowAccessSetTestInterlock(block);
}

- (void)clearInterlocks {
	if (self.rules.count == 0) return;
	MADVerifiedResultSetTestInterlock(nil);
	MADVerifiedRowAccessSetTestInterlock(nil);
}

- (void)handleInterlockStage:(NSString *)stage {
	NSNumber *prior = self.stageCounts[stage] ?: @0;
	NSNumber *count = @(prior.integerValue + 1);
	self.stageCounts[stage] = count;
	for (MADHarnessInterlockRule *rule in self.rules) {
		if (rule.fired || ![rule.stage isEqualToString: stage] || count.integerValue != rule.after) continue;
		rule.fired = YES;
		[self.interlockEvents addObject: @{
			@"stage": stage,
			@"action": rule.action,
			@"count": count,
		}];
		[self performInterlockAction: rule];
	}
}

- (void)performInterlockAction:(MADHarnessInterlockRule *)rule {
	NSString *action = rule.action;
	if ([action isEqualToString: @"cancel"]) {
		atomic_store(&_cancelRequested, YES);
		return;
	}
	if ([action isEqualToString: @"cancel_operation"]) {
		MADReportExportCancellation *token = [MADReportExportCancellation currentCancellation];
		if (token != nil) [token cancel];
		return;
	}
	if ([action isEqualToString: @"touch_file"]) {
		if (rule.file.length > 0) {
			[[NSFileManager defaultManager] createFileAtPath: rule.file contents: [NSData data] attributes: nil];
		}
		return;
	}
	if ([action isEqualToString: @"wait_file"]) {
		if (rule.file.length > 0) {
			double started = MADHarnessMonotonicSeconds();
			double limit = rule.timeout > 0 ? rule.timeout : 60.0;
			while (![[NSFileManager defaultManager] fileExistsAtPath: rule.file]) {
				if (MADHarnessMonotonicSeconds() - started > limit) break;
				MADHarnessSleepSeconds(0.02);
			}
		}
		return;
	}
	MADVerifiedResult *handle = self.lastHandle;
	if (handle == nil) return;
	if ([action isEqualToString: @"invalidate"]) {
		[handle invalidateWithReason: @"harness_interlock_invalidation"];
		return;
	}
	if ([action isEqualToString: @"damage-snapshot"]) {
		NSURL *directory = handle.snapshotDirectoryURL;
		NSString *generation = handle.generation;
		if (directory == nil || generation.length == 0) return;
		NSString *path = [directory.path stringByAppendingPathComponent:
			[NSString stringWithFormat: @"%@.maddb", generation]];
		FILE *file = fopen(path.fileSystemRepresentation, "r+b");
		if (file == NULL) return;
		if (fseek(file, 0, SEEK_END) == 0) {
			long length = ftell(file);
			long offset = length > 256 ? 256 : (length > 16 ? length - 16 : 0);
			if (offset >= 0 && fseek(file, offset, SEEK_SET) == 0) {
				int byte = fgetc(file);
				if (byte != EOF && fseek(file, offset, SEEK_SET) == 0) {
					fputc(byte ^ 0xFF, file);
					fflush(file);
				}
			}
		}
		fclose(file);
	}
}

- (nullable NSDictionary *)factsForDocumentURL:(NSURL *)documentURL
							evidenceSourcesOut:(NSArray<MADReceiptV3Source *> * _Nullable * _Nullable)sourcesOut
										 error:(NSError **)error {
	if (sourcesOut != NULL) *sourcesOut = nil;
	NSError *loadError = nil;
	MADCLIDocument *loaded = [MADCLIDocument documentWithURL: documentURL error: &loadError];
	if (loaded == nil) {
		if (error) *error = loadError ?: [NSError errorWithDomain: MADHarnessErrorDomain code: 10 userInfo:@{
			NSLocalizedDescriptionKey: @"The document could not be opened for engine facts." }];
		return nil;
	}
	id<MADDocumentDataProtocol> document = loaded.document;
	NSError *snapshotError = nil;
	MADExecutionDefinitionSnapshot *definition =
		[MADExecutionDefinitionSnapshot snapshotForDocument: document error: &snapshotError];
	if (definition == nil) {
		if (error) *error = snapshotError ?: [NSError errorWithDomain: MADHarnessErrorDomain code: 11 userInfo:@{
			NSLocalizedDescriptionKey: @"The execution definition could not be captured." }];
		return nil;
	}
	MADExecutionSourceContextSnapshot *sourceSnapshot =
		[MADExecutionSourceContextSnapshot snapshotForDocument: document
												   documentURL: documentURL
														 error: &snapshotError];
	if (sourceSnapshot == nil) {
		if (error) *error = snapshotError ?: [NSError errorWithDomain: MADHarnessErrorDomain code: 12 userInfo:@{
			NSLocalizedDescriptionKey: @"The effective source context could not be observed." }];
		return nil;
	}
	NSString *revision = MADPublicationDocumentFingerprint(documentURL, NULL) ?: @"";
	NSDictionary *trusted = [self.spec[@"trustedContext"] isKindOfClass: [NSDictionary class]]
		? self.spec[@"trustedContext"] : @{};
	NSString *keyId = MADHarnessString(trusted[@"keyId"]);
	NSString *sourceKey = MADHarnessString(trusted[@"sourceKey"]);
	NSArray<MADReceiptV3Source *> *derived = MADHarnessDeriveSources(sourceSnapshot, keyId, sourceKey, NULL);
	if (sourcesOut != NULL) *sourcesOut = derived;
	NSMutableArray *drivers = [NSMutableArray array];
	NSMutableArray *descriptorDigests = [NSMutableArray array];
	for (MADExecutionSourceFact *fact in sourceSnapshot.sourceFacts) {
		[drivers addObject: fact.driverToken ?: @"unknown"];
		[descriptorDigests addObject: fact.descriptorDigest ?: @""];
	}
	NSMutableDictionary *facts = [@{
		@"mode": definition.modeToken ?: @"",
		@"definitionScheme": definition.scheme ?: @"",
		@"definitionDigest": definition.digest ?: @"",
		@"requiredNodeIdentifiers": definition.requiredNodeIdentifiers ?: @[],
		@"parameterDeclared": @(definition.parameterDeclared),
		@"parameterDeclarationDigest": definition.parameterDeclarationDigest ?: @"",
		@"sourceContextScheme": sourceSnapshot.scheme ?: @"",
		@"sourceContextDigest": sourceSnapshot.digest ?: @"",
		@"sourceCount": @(sourceSnapshot.sourceFacts.count),
		@"sourceDrivers": [drivers copy],
		@"sourceDescriptorDigests": [descriptorDigests copy],
		@"observedSessionOverride": @(sourceSnapshot.observedSessionConnectionOverride),
		@"documentRevision": revision,
		@"observedFacts": @"definitionDigest,requiredNodeIdentifiers,parameterDeclarationDigest,sourceContextDigest,sourceDrivers,documentRevision",
		@"injectedFacts": @"trustedContext keyId/binding/sourceKey derive synthetic source identity tokens; parameter fingerprint is caller-supplied test binding",
	} mutableCopy];
	if (derived != nil) {
		NSMutableArray *tokenRecords = [NSMutableArray array];
		for (MADReceiptV3Source *source in derived) {
			[tokenRecords addObject: @{
				@"driver": source.driver ?: @"",
				@"identityScheme": source.identityScheme ?: @"",
				@"identityAlgorithm": source.identityAlgorithm ?: @"",
				@"identityKeyId": source.identityKeyId ?: @"",
				@"identityDigest": source.identityDigest ?: @"",
			}];
		}
		facts[@"derivedSources"] = [tokenRecords copy];
	}
	self.lastFacts = [facts copy];
	return [facts copy];
}

- (MADVerifiedResultEvidence *)evidenceFromSpecWithError:(NSError **)error {
	NSDictionary *evidenceSpec = self.spec[@"evidence"];
	if (![evidenceSpec isKindOfClass: [NSDictionary class]]) evidenceSpec = @{};
	BOOL derive = [evidenceSpec[@"deriveFromDocument"] isKindOfClass: [NSNumber class]] &&
		[evidenceSpec[@"deriveFromDocument"] boolValue];
	if (derive) {
		NSString *docPath = MADHarnessString(self.spec[@"document"]);
		if (docPath.length == 0) {
			if (error) *error = [NSError errorWithDomain: MADHarnessErrorDomain code: 13 userInfo:@{
				NSLocalizedDescriptionKey: @"A deriveFromDocument specification needs a document." }];
			return nil;
		}
		NSURL *documentURL = [NSURL fileURLWithPath: docPath];
		NSArray<MADReceiptV3Source *> *derivedSources = nil;
		NSError *factError = nil;
		NSDictionary *facts = [self factsForDocumentURL: documentURL
									 evidenceSourcesOut: &derivedSources
												  error: &factError];
		if (facts == nil) {
			if (error) *error = factError;
			return nil;
		}
		NSDictionary *trusted = [self.spec[@"trustedContext"] isKindOfClass: [NSDictionary class]]
			? self.spec[@"trustedContext"] : @{};
		NSString *definitionDigest = facts[@"definitionDigest"];
		NSString *contextKeyId = MADHarnessString(trusted[@"keyId"]);
		NSString *contextBinding = MADHarnessString(trusted[@"binding"]);
		NSArray<MADReceiptV3Source *> *expectedSources = derivedSources;
		NSArray<NSString *> *nodeIdentifiers = facts[@"requiredNodeIdentifiers"];
		id declaredRaw = facts[@"parameterDeclared"];
		NSNumber *parameterDeclared = [declaredRaw isKindOfClass: [NSNumber class]] ? declaredRaw : nil;
		NSString *declarationDigest = facts[@"parameterDeclarationDigest"];
		MADReceiptV3Fingerprint *fingerprint = nil;
		id rawFingerprint = evidenceSpec[@"parameterValueFingerprint"];
		if ([rawFingerprint isKindOfClass: [NSDictionary class]]) {
			fingerprint = [[MADReceiptV3Fingerprint alloc]
				initWithScheme: MADHarnessString(rawFingerprint[@"scheme"]) ?: @""
					 algorithm: MADHarnessString(rawFingerprint[@"algorithm"]) ?: @""
						 keyId: MADHarnessString(rawFingerprint[@"keyId"]) ?: @""
						digest: MADHarnessString(rawFingerprint[@"digest"]) ?: @""];
		}
		NSString *currentRevision = facts[@"documentRevision"];

		id value = evidenceSpec[@"executionDefinitionDigest"];
		if (value != nil) definitionDigest = [value isKindOfClass: [NSString class]] ? value : nil;
		value = evidenceSpec[@"executionContextKeyId"];
		if (value != nil) contextKeyId = [value isKindOfClass: [NSString class]] ? value : nil;
		value = evidenceSpec[@"executionContextBinding"];
		if (value != nil) contextBinding = [value isKindOfClass: [NSString class]] ? value : nil;
		value = evidenceSpec[@"expectedSources"];
		if (value != nil) {
			if ([value isKindOfClass: [NSArray class]]) {
				expectedSources = MADHarnessParseSources(value, error);
				if (expectedSources == nil) return nil;
			} else {
				expectedSources = nil;
			}
		}
		value = evidenceSpec[@"requiredNodeIdentifiers"];
		if (value != nil) {
			if ([value isKindOfClass: [NSArray class]]) {
				NSMutableArray *nodes = [NSMutableArray array];
				for (id node in (NSArray *)value) {
					if ([node isKindOfClass: [NSString class]]) [nodes addObject: node];
				}
				nodeIdentifiers = [nodes copy];
			} else {
				nodeIdentifiers = nil;
			}
		}
		value = evidenceSpec[@"parameterDeclared"];
		if (value != nil) {
			parameterDeclared = [value isKindOfClass: [NSNumber class]] ? value : nil;
		}
		value = evidenceSpec[@"parameterDeclarationDigest"];
		if (value != nil) {
			declarationDigest = [value isKindOfClass: [NSString class]] ? value : nil;
		}
		value = evidenceSpec[@"parameterValueFingerprint"];
		if (value != nil) {
			if ([value isKindOfClass: [NSDictionary class]]) {
				fingerprint = [[MADReceiptV3Fingerprint alloc]
					initWithScheme: MADHarnessString(value[@"scheme"]) ?: @""
						 algorithm: MADHarnessString(value[@"algorithm"]) ?: @""
							 keyId: MADHarnessString(value[@"keyId"]) ?: @""
							digest: MADHarnessString(value[@"digest"]) ?: @""];
			} else {
				fingerprint = nil;
			}
		}
		value = evidenceSpec[@"currentDocumentRevision"];
		if (value != nil) {
			currentRevision = [value isKindOfClass: [NSString class]] ? value : nil;
		}
		return [[MADVerifiedResultEvidence alloc]
			initWithExecutionDefinitionDigest: definitionDigest
					   executionContextKeyId: contextKeyId
					executionContextBinding: contextBinding
							  expectedSources: expectedSources
					 requiredNodeIdentifiers: nodeIdentifiers
						   parameterDeclared: parameterDeclared
				  parameterDeclarationDigest: declarationDigest
				  parameterValueFingerprint: fingerprint
				  currentDocumentRevision: currentRevision];
	}
	NSArray *rawSources = evidenceSpec[@"sources"];
	NSArray<MADReceiptV3Source *> *sources = nil;
	if ([rawSources isKindOfClass: [NSArray class]]) {
		sources = MADHarnessParseSources(rawSources, error);
		if (sources == nil) return nil;
	}
	NSNumber *parameterDeclared = nil;
	id declaredRaw = evidenceSpec[@"parameterDeclared"];
	if ([declaredRaw isKindOfClass: [NSNumber class]]) parameterDeclared = declaredRaw;
	MADReceiptV3Fingerprint *fingerprint = nil;
	id rawFingerprint = evidenceSpec[@"parameterValueFingerprint"];
	if ([rawFingerprint isKindOfClass: [NSDictionary class]]) {
		fingerprint = [[MADReceiptV3Fingerprint alloc]
			initWithScheme: MADHarnessString(rawFingerprint[@"scheme"]) ?: @""
				 algorithm: MADHarnessString(rawFingerprint[@"algorithm"]) ?: @""
					 keyId: MADHarnessString(rawFingerprint[@"keyId"]) ?: @""
					digest: MADHarnessString(rawFingerprint[@"digest"]) ?: @""];
	}
	NSArray<NSString *> *nodeIdentifiers = @[];
	id rawNodes = evidenceSpec[@"requiredNodeIdentifiers"];
	if ([rawNodes isKindOfClass: [NSArray class]]) {
		NSMutableArray *nodes = [NSMutableArray array];
		for (id node in rawNodes) {
			if ([node isKindOfClass: [NSString class]]) [nodes addObject: node];
		}
		nodeIdentifiers = [nodes copy];
	}
	return [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest: MADHarnessString(evidenceSpec[@"executionDefinitionDigest"])
				   executionContextKeyId: MADHarnessString(evidenceSpec[@"executionContextKeyId"])
				executionContextBinding: MADHarnessString(evidenceSpec[@"executionContextBinding"])
						  expectedSources: sources
				 requiredNodeIdentifiers: nodeIdentifiers
					   parameterDeclared: parameterDeclared
			  parameterDeclarationDigest: MADHarnessString(evidenceSpec[@"parameterDeclarationDigest"])
			  parameterValueFingerprint: fingerprint
			  currentDocumentRevision: MADHarnessString(evidenceSpec[@"currentDocumentRevision"])];
}

- (MADVerifiedResultOptions *)optionsFromSpec {
	MADVerifiedResultOptions *options = [[MADVerifiedResultOptions alloc] init];
	NSDictionary *optionsSpec = self.spec[@"options"];
	if (![optionsSpec isKindOfClass: [NSDictionary class]]) optionsSpec = @{};
	NSString *adapter = MADHarnessString(optionsSpec[@"adapter"]);
	if ([adapter isEqualToString: @"descriptor"]) options.adapter = MADVerifiedResultAdapterDescriptorPath;
	else if ([adapter isEqualToString: @"snapshot"]) options.adapter = MADVerifiedResultAdapterPrivateSnapshot;
	else options.adapter = MADVerifiedResultAdapterAutomatic;
	options.expectedPublicationId = MADHarnessString(optionsSpec[@"publicationId"]);
	NSDictionary *generations = optionsSpec[@"expectedGenerations"];
	if ([generations isKindOfClass: [NSDictionary class]]) options.expectedGenerationsByQueryIdentifier = generations;
	NSArray *selected = optionsSpec[@"selectedQueryIdentifiers"];
	if ([selected isKindOfClass: [NSArray class]] && selected.count > 0) {
		options.selectedQueryIdentifiers = selected;
	} else {
		options.selectedQueryIdentifiers = @[ @"0" ];
	}
	NSString *depth = MADHarnessString(optionsSpec[@"verificationDepth"]);
	options.verificationDepth = [depth isEqualToString: @"content-verified"]
		? MADVerifiedResultVerificationDepthContentVerified
		: MADVerifiedResultVerificationDepthMetadataOnly;
	if ([optionsSpec[@"lockTimeout"] isKindOfClass: [NSNumber class]]) {
		options.lockTimeout = [optionsSpec[@"lockTimeout"] doubleValue];
	}
	if ([optionsSpec[@"closeTimeout"] isKindOfClass: [NSNumber class]]) {
		options.closeTimeout = [optionsSpec[@"closeTimeout"] doubleValue];
	}
	return options;
}

- (nullable MADVerifiedResult *)openHandleForDocumentURL:(NSURL *)documentURL error:(NSError **)error {
	NSString *expectedPath = MADHarnessString(self.spec[@"document"]);
	NSString *requestedPath = documentURL.path.stringByStandardizingPath;
	if (expectedPath.length == 0 ||
		![requestedPath isEqualToString: expectedPath.stringByStandardizingPath]) {
		return nil;
	}
	NSString *expectedSHA = MADHarnessString(self.spec[@"documentSha256"]);
	NSString *actualSHA = MADPublicationDocumentFingerprint(documentURL, NULL);
	if (expectedSHA.length > 0 &&
		(actualSHA == nil || [actualSHA caseInsensitiveCompare: expectedSHA] != NSOrderedSame)) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The document changed after its verified result was provisioned.", @"read", nil, nil);
		}
		[self.openAttempts addObject: @{ @"error": MADHarnessErrorTokens(*error) }];
		return nil;
	}
	NSError *buildError = nil;
	MADVerifiedResultEvidence *evidence = nil;
	MADVerifiedResultOptions *options = nil;
	@try {
		evidence = [self evidenceFromSpecWithError: &buildError];
		options = [self optionsFromSpec];
	} @catch (NSException *exception) {
		buildError = [NSError errorWithDomain: MADHarnessErrorDomain code: 2 userInfo: @{
			NSLocalizedDescriptionKey: @"The verification evidence is malformed." }];
	}
	if (evidence == nil) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"Required verification evidence is unavailable.", @"read", nil, nil);
		}
		[self.openAttempts addObject: @{ @"error": MADHarnessErrorTokens(*error) }];
		return nil;
	}
	NSURL *cacheDirectory = [documentURL URLByDeletingLastPathComponent];
	(void)cacheDirectory;
	NSURL *documentCache = nil;
	MADCLIDocument *document = [MADCLIDocument documentWithURL: documentURL error: &buildError];
	if (document != nil) {
		documentCache = document.document.urlDataTableCache.URLByDeletingLastPathComponent;
	}
	if (documentCache == nil) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The document's result cache location could not be located.", @"read", nil, nil);
		}
		[self.openAttempts addObject: @{ @"error": MADHarnessErrorTokens(*error) }];
		return nil;
	}
	__weak MADHarnessProvider *weakSelf = self;
	NSError *openError = nil;
	MADVerifiedResult *handle = nil;
	@try {
		handle = [MADVerifiedResult openVerifiedResultInCacheDirectory: documentCache
															  evidence: evidence
															   options: options
														  cancellation: ^BOOL{
			MADHarnessProvider *strongSelf = weakSelf;
			return strongSelf != nil && atomic_load(&strongSelf->_cancelRequested);
		} error: &openError];
	} @catch (NSException *exception) {
		(void)exception;
		openError = [NSError errorWithDomain: MADHarnessErrorDomain code: 3 userInfo: @{
			NSLocalizedDescriptionKey: @"The verified publication could not be opened." }];
	}
	if (handle == nil) {
		if (error != NULL) *error = openError;
		NSMutableDictionary *attempt = [NSMutableDictionary dictionary];
		attempt[@"error"] = MADHarnessErrorTokens(openError);
		[self.openAttempts addObject: [attempt copy]];
		[self writeReport];
		return nil;
	}
	[self.openAttempts addObject: @{ @"opened": @YES }];
	self.lastHandle = handle;
	return handle;
}

- (nullable MADVerifiedResultDelivery *)verifiedDeliveryForDocumentAtURL:(NSURL *)documentURL
																error:(NSError **)error {
	if (![self.spec[@"evidence"] isKindOfClass:[NSDictionary class]]) return nil;
	@try {
		MADVerifiedResult *handle = [self openHandleForDocumentURL: documentURL error: error];
		if (handle == nil) return nil;
		NSDictionary *binding = self.spec[@"binding"];
		if (![binding isKindOfClass: [NSDictionary class]]) binding = @{};
		NSDictionary *normalized = binding[@"normalizedParameterValues"];
		if (![normalized isKindOfClass: [NSDictionary class]]) normalized = nil;
		NSError *deliveryError = nil;
		MADVerifiedResultDelivery *delivery = [[MADVerifiedResultDelivery alloc]
			initWithHandle: handle
			   documentURL: documentURL
		 documentFingerprint: MADHarnessString(self.spec[@"documentSha256"]) ?: @""
		parameterDeclarationDigest: MADHarnessString(binding[@"parameterDeclarationDigest"])
		normalizedParameterValues: normalized
					 error: &deliveryError];
		if (delivery == nil) {
			[handle closeWithError: NULL];
			if (error != NULL) *error = deliveryError;
			[self.openAttempts addObject: @{ @"deliveryError": MADHarnessErrorTokens(deliveryError) }];
			[self writeReport];
			return nil;
		}
		[self.reportedHandles addObject: handle];
		[self.deliveryInfo addObject: @{ @"publicationId": handle.publicationId ?: @"",
										 @"generation": handle.generation ?: @"" }];
		[self writeReport];
		return delivery;
	} @catch (NSException *exception) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verification evidence is malformed.", @"read", nil, nil);
		}
		return nil;
	}
}

- (NSDictionary *)handleRecordForIndex:(NSUInteger)index {
	if (index >= self.reportedHandles.count) return @{};
	MADVerifiedResult *handle = self.reportedHandles[index];
	NSDictionary *info = self.deliveryInfo[index];
	NSString *adapter = handle.adapterUsed == MADVerifiedResultAdapterDescriptorPath ? @"descriptor"
		: (handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot ? @"snapshot" : @"none");
	NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
	BOOL snapshotExists = snapshotDirectory != nil &&
		[[NSFileManager defaultManager] fileExistsAtPath: snapshotDirectory.path];
	return @{
		@"publicationId": info[@"publicationId"] ?: @"",
		@"generation": info[@"generation"] ?: @"",
		@"publishedAt": handle.publishedAt ?: @"",
		@"executedAt": handle.executedAt ?: @"",
		@"warnings": handle.warnings ?: @[],
		@"adapterUsed": adapter,
		@"snapshotDirectoryURL": snapshotDirectory.path ?: [NSNull null],
		@"snapshotDirectoryExists": @(snapshotExists),
		@"isClosed": @(handle.isClosed),
		@"isInvalidated": @(handle.isInvalidated),
		@"totalMapBytesVerified": @(handle.totalMapBytesVerified),
		@"totalRowBytesVerified": @(handle.totalRowBytesVerified),
		@"totalSnapshotBytesCopied": @(handle.totalSnapshotBytesCopied),
		@"retainedMapBytes": @(handle.retainedMapBytes),
		@"peakRetainedMapBytes": @(handle.peakRetainedMapBytes),
		@"activeLeaseCount": @(handle.activeLeaseCount),
		@"leasedConnectionCount": @(handle.leasedConnectionCount),
		@"pendingConnectionCount": @(handle.pendingConnectionCount),
		@"hasActivePins": @(handle.hasActivePins),
	};
}

- (NSArray *)liveDocumentRecords {
	NSArray *documents = nil;
	@synchronized (self) {
		documents = [self.attachedDocuments copy];
	}
	NSMutableArray *records = [NSMutableArray arrayWithCapacity:documents.count];
	for (id document in documents) {
		NSMutableDictionary *record = [NSMutableDictionary dictionary];
		NSString *path = @"";
		if ([document respondsToSelector:@selector(fileURL)]) {
			NSURL *url = [(id)document fileURL];
			path = url.path ?: @"";
		}
		record[@"documentPath"] = path;
		MADDocumentExecution *execution = MADReceiptV3WriterExecutionForDocument(document);
		if (execution == nil) {
			record[@"error"] = @"no_shared_execution";
			[records addObject:[record copy]];
			continue;
		}
		MADDataResult *root = execution.currentResult;
		record[@"rootGeneration"] = root.identifier ?: @"";
		record[@"rootRowCount"] = @(root.numberOfRows);
		record[@"rootRowFile"] = root.rowDatabaseURL.lastPathComponent ?: @"";
		record[@"rootMapFile"] = root.columnMapURL.lastPathComponent ?: @"";
		NSMutableDictionary *nodes = [NSMutableDictionary dictionary];
		for (NSNumber *key in execution.nodeResults) {
			MADDataResult *node = execution.nodeResults[key];
			nodes[key.stringValue] = @{
				@"generation": node.identifier ?: @"",
				@"rowCount": @(node.numberOfRows),
				@"rowFile": node.rowDatabaseURL.lastPathComponent ?: @"",
				@"mapFile": node.columnMapURL.lastPathComponent ?: @"",
			};
		}
		record[@"nodes"] = [nodes copy];
		NSString *state = @"missing";
		switch (execution.publicationLoadState) {
			case MADDocumentPublicationLoadStateMissing: state = @"missing"; break;
			case MADDocumentPublicationLoadStateLegacy: state = @"legacy"; break;
			case MADDocumentPublicationLoadStateVerified: state = @"verified"; break;
			case MADDocumentPublicationLoadStateInvalid: state = @"invalid"; break;
		}
		record[@"publicationLoadState"] = state;
		record[@"publicationLoadError"] = execution.publicationLoadError != nil
			? MADHarnessErrorTokens(execution.publicationLoadError) : [NSNull null];
		record[@"manifest"] = execution.currentPublicationManifest ?: [NSNull null];
		MADPublicationPin *rootPin = execution.currentResultPin;
		record[@"rootPinGeneration"] = rootPin.generation ?: @"";
		NSMutableArray *pinMarkers = [NSMutableArray array];
		NSMutableSet *pinGenerations = [NSMutableSet set];
		NSString *cachePath = execution.cacheDirectory.path ?: @"";
		NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:cachePath error:NULL] ?: @[];
		for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
			if (![name hasPrefix:@".mad-serve-pin-"]) continue;
			[pinMarkers addObject:name];
			NSString *rest = [name substringFromIndex:@".mad-serve-pin-".length];
			if (rest.length >= 36) [pinGenerations addObject:[rest substringToIndex:36]];
		}
		record[@"pinMarkerFiles"] = [pinMarkers copy];
		record[@"pinMarkerGenerations"] = [[pinGenerations allObjects] sortedArrayUsingSelector:@selector(compare:)];
		[records addObject:[record copy]];
	}
	return [records copy];
}

- (void)writeReport {
	if (self.reportPath.length == 0) return;
	NSMutableArray *handles = [NSMutableArray arrayWithCapacity: self.reportedHandles.count];
	for (NSUInteger index = 0; index < self.reportedHandles.count; index++) {
		[handles addObject: [self handleRecordForIndex: index]];
	}
	NSMutableDictionary *report = [NSMutableDictionary dictionary];
	report[@"mode"] = self.mode ?: @"";
	report[@"exitStatus"] = @(self.exitStatus);
	report[@"openAttempts"] = self.openAttempts;
	report[@"handles"] = handles;
	report[@"interlockEvents"] = self.interlockEvents;
	report[@"provisioning"] = self.spec[@"__provisionReport"] ?: @{};
	report[@"writerResults"] = self.writerResults ?: @[];
	report[@"captureRecords"] = self.captureRecords ?: @[];
	report[@"attachedDocuments"] = [self liveDocumentRecords];
	report[@"commitValidatorEvents"] = self.commitValidatorEvents ?: @[];
	report[@"commitObserverEvents"] = self.commitObserverEvents ?: @[];
	report[@"stagingDiagnostics"] = MADHarnessStagingDiagnosticsRecord();
	report[@"maxRSSKiB"] = @(MADHarnessMaxRSSKiB());
	if (self.lastFacts != nil && [self.mode isEqualToString:@"definition"]) report[@"facts"] = self.lastFacts;
	if (self.projectionReport != nil) report[@"projection"] = self.projectionReport;
	if (self.modeReport != nil) report[@"renderMode"] = self.modeReport;
	MADHarnessWriteJSON(self.reportPath, report);
}

@end

#pragma mark - Fixture provisioning

static BOOL MADHarnessProvisionFromSpec(NSDictionary *spec, NSMutableDictionary *reportOut) {
	NSDictionary *provision = spec[@"provision"];
	if (![provision isKindOfClass: [NSDictionary class]]) {
		reportOut[@"skipped"] = @YES;
		return YES;
	}
	NSString *docPath = MADHarnessString(spec[@"document"]);
	if (docPath.length == 0) {
		reportOut[@"error"] = @"missing document path";
		return NO;
	}
	NSURL *docURL = [NSURL fileURLWithPath: docPath];
	NSError *error = nil;
	MADCLIDocument *document = [MADCLIDocument documentWithURL: docURL error: &error];
	if (document == nil) {
		reportOut[@"error"] = @"document open failed";
		return NO;
	}
	NSURL *cacheDirectory = document.document.urlDataTableCache.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil) {
		reportOut[@"error"] = @"document has no cache location";
		return NO;
	}
	NSString *declaredDirectory = MADHarnessString(provision[@"cacheDirectory"]);
	if (declaredDirectory.length > 0) reportOut[@"declaredCacheDirectory"] = declaredDirectory;
	reportOut[@"cacheDirectory"] = cacheDirectory.path ?: @"";
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory createIfMissing: YES error: &error]) {
		reportOut[@"error"] = @"managed cache directory preparation failed";
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSSet *keep = [NSSet setWithArray: @[ @".publication.lock" ]];
	NSArray *keepRaw = provision[@"keep"];
	if ([keepRaw isKindOfClass: [NSArray class]]) {
		NSMutableSet *merged = [keep mutableCopy];
		for (id name in keepRaw) if ([name isKindOfClass: [NSString class]]) [merged addObject: name];
		keep = [merged copy];
	}
	NSArray *existing = [fileManager contentsOfDirectoryAtPath: cacheDirectory.path error: &error];
	if (existing == nil) {
		reportOut[@"error"] = @"cache directory listing failed";
		return NO;
	}
	for (NSString *name in existing) {
		if ([keep containsObject: name]) continue;
		[fileManager removeItemAtPath: [cacheDirectory.path stringByAppendingPathComponent: name] error: NULL];
	}
	NSArray *files = provision[@"files"];
	NSMutableArray *written = [NSMutableArray array];
	if ([files isKindOfClass: [NSArray class]]) {
		for (id raw in files) {
			if (![raw isKindOfClass: [NSDictionary class]]) continue;
			NSString *name = MADHarnessString(raw[@"name"]);
			NSString *source = MADHarnessString(raw[@"source"]);
			if (name.length == 0 || source.length == 0 || [name containsString: @"/"] || [name containsString: @"\\"]) {
				reportOut[@"error"] = @"invalid provision file entry";
				return NO;
			}
			NSData *data = [NSData dataWithContentsOfFile: source];
			if (data == nil) {
				reportOut[@"error"] = @"provision source read failed";
				return NO;
			}
			NSURL *destination = [cacheDirectory URLByAppendingPathComponent: name];
			if (![MADPrivateStorage writePrivateData: data toURL: destination error: &error]) {
				reportOut[@"error"] = @"private publication write failed";
				return NO;
			}
			[written addObject: name];
		}
	}
	reportOut[@"files"] = [written copy];
	return YES;
}

#pragma mark - Projection self-test

static NSDictionary *MADHarnessViewRecord(MADVerifiedResultView *view, NSError *error) {
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	if (view == nil) {
		record[@"error"] = MADHarnessErrorTokens(error);
		return [record copy];
	}
	record[@"operation"] = view.operation == MADVerifiedResultOperationInspectMetadata ? @"inspect-metadata"
		: (view.operation == MADVerifiedResultOperationInspectStructure ? @"inspect-structure" : @"consume-rows");
	record[@"queryIdentifier"] = view.queryIdentifier ?: @"";
	record[@"generation"] = view.generation ?: @"";
	record[@"publishedAt"] = view.publishedAt ?: @"";
	record[@"metadataValidated"] = @(view.metadataValidated);
	record[@"declaredRowCount"] = view.declaredRowCount ?: [NSNull null];
	record[@"observedRowCount"] = view.observedRowCount ?: [NSNull null];
	record[@"structureState"] = MADHarnessStateToken(view.structureState);
	record[@"contentVerificationState"] = MADHarnessContentToken(view.contentVerificationState);
	record[@"structurallyAvailable"] = @(view.structurallyAvailable);
	record[@"contentVerified"] = @(view.contentVerified);
	record[@"mayConsumeRows"] = @(view.mayConsumeRows);
	record[@"rowConsumptionRefusalReason"] = view.rowConsumptionRefusalReason ?: [NSNull null];
	record[@"declaredOnly"] = @(view.declaredOnly);
	record[@"reusedCurrentVerification"] = @(view.reusedCurrentVerification);
	record[@"mapBytesVerifiedDuringObservation"] = @(view.mapBytesVerifiedDuringObservation);
	record[@"rowBytesHashedDuringObservation"] = @(view.rowBytesHashedDuringObservation);
	record[@"snapshotBytesCopiedDuringObservation"] = @(view.snapshotBytesCopiedDuringObservation);
	record[@"cancelled"] = @(view.cancelled);
	record[@"failureError"] = view.failureError != nil ? MADHarnessErrorTokens(view.failureError) : [NSNull null];
	if (error != nil) record[@"error"] = MADHarnessErrorTokens(error);
	return [record copy];
}

static NSDictionary *MADHarnessRawObservationRecord(MADVerifiedResultObservation *observation, NSString *queryIdentifier) {
	if (observation == nil) return @{};
	MADVerifiedResultEntryObservation *entry = [observation entryObservationForQueryIdentifier: queryIdentifier];
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	record[@"operation"] = observation.operation == MADVerifiedResultOperationInspectMetadata ? @"inspect-metadata"
		: (observation.operation == MADVerifiedResultOperationInspectStructure ? @"inspect-structure" : @"consume-rows");
	record[@"metadataValidated"] = @(observation.metadataValidated);
	record[@"selectionCurrent"] = @(observation.selectionCurrent);
	record[@"structurallyAvailable"] = @(observation.structurallyAvailable);
	record[@"contentVerified"] = @(observation.contentVerified);
	record[@"mayConsumeRows"] = @(observation.mayConsumeRows);
	record[@"rowConsumptionRefusalReason"] = observation.rowConsumptionRefusalReason ?: [NSNull null];
	record[@"mapBytesVerifiedDuringObservation"] = @(observation.mapBytesVerifiedDuringObservation);
	record[@"rowBytesHashedDuringObservation"] = @(observation.rowBytesHashedDuringObservation);
	record[@"snapshotBytesCopiedDuringObservation"] = @(observation.snapshotBytesCopiedDuringObservation);
	record[@"entry"] = entry != nil ? @{
		@"declaredRowCount": entry.declaredRowCount ?: [NSNull null],
		@"observedRowCount": entry.observedRowCount ?: [NSNull null],
		@"structureState": MADHarnessStateToken(entry.structureState),
		@"contentVerificationState": MADHarnessContentToken(entry.contentVerificationState),
		@"rowContentDigestVerified": @(entry.rowContentDigestVerified),
		@"structurallyAvailable": @(entry.structurallyAvailable),
		@"mayConsumeRows": @(entry.rowConsumptionPermitted),
		@"failureError": entry.failureError != nil ? MADHarnessErrorTokens(entry.failureError) : [NSNull null],
	} : [NSNull null];
	if (observation.failureError != nil) record[@"failureError"] = MADHarnessErrorTokens(observation.failureError);
	return [record copy];
}

static NSDictionary *MADHarnessTotals(MADVerifiedResult *handle) {
	return @{
		@"map": @(handle.totalMapBytesVerified),
		@"row": @(handle.totalRowBytesVerified),
		@"snapshot": @(handle.totalSnapshotBytesCopied),
	};
}

static NSDictionary *MADHarnessEntryRecord(MADVerifiedResultEntry *entry) {
	if (entry == nil) return @{};
	return @{
		@"declaredRowCount": @(entry.declaredRowCount),
		@"observedRowCount": entry.observedRowCount ?: [NSNull null],
		@"structureState": MADHarnessStateToken(entry.structureState),
		@"contentVerificationState": MADHarnessContentToken(entry.contentVerificationState),
		@"rowContentVerified": @(entry.rowContentVerified),
		@"rowContentDigestVerified": @(entry.rowContentDigestVerified),
	};
}

static int MADHarnessRunProjection(MADHarnessProvider *provider, NSDictionary *spec) {
	NSError *error = nil;
	NSString *docPath = MADHarnessString(spec[@"document"]);
	if (docPath.length == 0) return 2;
	NSURL *docURL = [NSURL fileURLWithPath: docPath];
	MADVerifiedResult *handle = [provider openHandleForDocumentURL: docURL error: &error];
	if (handle == nil) {
		provider.projectionReport = @{ @"openError": MADHarnessErrorTokens(error) };
		return 1;
	}
	provider.lastHandle = handle;
	[provider.reportedHandles addObject: handle];
	[provider.deliveryInfo addObject: @{ @"publicationId": handle.publicationId ?: @"",
										 @"generation": handle.generation ?: @"" }];
	NSDictionary *binding = spec[@"binding"];
	if (![binding isKindOfClass: [NSDictionary class]]) binding = @{};
	NSDictionary *normalized = binding[@"normalizedParameterValues"];
	if (![normalized isKindOfClass: [NSDictionary class]]) normalized = nil;
	NSError *deliveryError = nil;
	MADVerifiedResultDelivery *delivery = [[MADVerifiedResultDelivery alloc]
		initWithHandle: handle
		   documentURL: docURL
	 documentFingerprint: MADHarnessString(spec[@"documentSha256"]) ?: @""
parameterDeclarationDigest: MADHarnessString(binding[@"parameterDeclarationDigest"])
normalizedParameterValues: normalized
				 error: &deliveryError];
	if (delivery == nil) {
		provider.projectionReport = @{ @"deliveryError": MADHarnessErrorTokens(deliveryError) };
		[handle closeWithError: NULL];
		return 1;
	}
	NSArray *steps = spec[@"projection"];
	NSMutableArray *records = [NSMutableArray array];
	MADVerifiedResultView *lastView = nil;
	for (id raw in [steps isKindOfClass: [NSArray class]] ? steps : @[]) {
		if (![raw isKindOfClass: [NSDictionary class]]) continue;
		NSString *op = MADHarnessString(raw[@"op"]) ?: @"";
		NSString *query = MADHarnessString(raw[@"query"]) ?: @"0";
		BOOL fresh = [raw[@"fresh"] isKindOfClass: [NSNumber class]] && [raw[@"fresh"] boolValue];
		NSMutableDictionary *record = [NSMutableDictionary dictionary];
		record[@"op"] = op;
		record[@"query"] = query;
		record[@"totalsBefore"] = MADHarnessTotals(handle);
		NSError *stepError = nil;
		if ([op isEqualToString: @"metadata"]) {
			MADVerifiedResultView *view = [delivery metadataViewForQueryIdentifier: query error: &stepError];
			lastView = view;
			[record addEntriesFromDictionary: MADHarnessViewRecord(view, stepError)];
			record[@"op"] = @"metadata";
		} else if ([op isEqualToString: @"structure"] || [op isEqualToString: @"consume"]) {
			MADVerifiedResultView *view = [op isEqualToString: @"structure"]
				? [delivery structureViewForQueryIdentifier: query freshContent: fresh error: &stepError]
				: [delivery consumeViewForQueryIdentifier: query freshContent: fresh error: &stepError];
			lastView = view;
			[record addEntriesFromDictionary: MADHarnessViewRecord(view, stepError)];
			record[@"op"] = op;
		} else if ([op isEqualToString: @"raw-metadata"] || [op isEqualToString: @"raw-structure"] ||
				   [op isEqualToString: @"raw-consume"]) {
			MADVerifiedResultOperation operation = [op isEqualToString: @"raw-metadata"]
				? MADVerifiedResultOperationInspectMetadata
				: ([op isEqualToString: @"raw-structure"]
				   ? MADVerifiedResultOperationInspectStructure : MADVerifiedResultOperationConsumeRows);
			MADVerifiedResultObservation *observation = [handle observeOperation: operation
															   queryIdentifiers: @[ query ]
																  freshContent: fresh
																		 error: NULL];
			[record addEntriesFromDictionary: MADHarnessRawObservationRecord(observation, query)];
			record[@"op"] = op;
		} else if ([op isEqualToString: @"revalidate-last"]) {
			NSDictionary *tokens = nil;
			BOOL ok = lastView != nil && [delivery revalidateView: lastView error: &stepError];
			tokens = stepError != nil ? MADHarnessErrorTokens(stepError) : nil;
			record[@"revalidated"] = @(ok);
			if (tokens != nil) record[@"error"] = tokens;
		} else if ([op isEqualToString: @"entry"]) {
			record[@"entry"] = MADHarnessEntryRecord([handle entryForQueryIdentifier: query]);
		} else if ([op isEqualToString: @"close"]) {
			BOOL ok = [delivery closeWithError: &stepError];
			record[@"closed"] = @(ok);
			if (stepError != nil) record[@"error"] = MADHarnessErrorTokens(stepError);
		} else {
			record[@"unknown"] = @YES;
		}
		record[@"totalsAfter"] = MADHarnessTotals(handle);
		record[@"entryAfter"] = MADHarnessEntryRecord([handle entryForQueryIdentifier: query]);
		[records addObject: [record copy]];
	}
	[delivery closeWithError: NULL];
	provider.projectionReport = @{ @"steps": [records copy] };
	return 0;
}

#pragma mark - Definition facts mode

static int MADHarnessRunDefinition(MADHarnessProvider *provider, NSDictionary *spec) {
	NSString *docPath = MADHarnessString(spec[@"document"]);
	if (docPath.length == 0) return 2;
	NSError *error = nil;
	NSArray<MADReceiptV3Source *> *sources = nil;
	NSDictionary *facts = [provider factsForDocumentURL:[NSURL fileURLWithPath: docPath]
									evidenceSourcesOut:&sources
												 error:&error];
	if (facts == nil) {
		provider.lastFacts = @{ @"error": MADHarnessErrorTokens(error) };
		return 1;
	}
	id iterationsValue = spec[@"benchmarkIterations"];
	if ([iterationsValue isKindOfClass: [NSNumber class]] && [iterationsValue integerValue] > 0) {
		NSUInteger iterations = (NSUInteger)[iterationsValue integerValue];
		NSURL *documentURL = [NSURL fileURLWithPath: docPath];
		NSError *loadError = nil;
		MADCLIDocument *loaded = [MADCLIDocument documentWithURL: documentURL error: &loadError];
		if (loaded == nil) {
			provider.lastFacts = @{ @"error": MADHarnessErrorTokens(loadError) };
			return 1;
		}
		id<MADDocumentDataProtocol> document = loaded.document;
		NSDate *start = [NSDate date];
		MADExecutionDefinitionSnapshot *definition = nil;
		for (NSUInteger i = 0; i < iterations; i++) {
			definition = [MADExecutionDefinitionSnapshot snapshotForDocument: document error: &loadError];
			if (definition == nil) break;
		}
		double definitionSeconds = -[start timeIntervalSinceNow];
		start = [NSDate date];
		MADExecutionSourceContextSnapshot *sourceContext = nil;
		for (NSUInteger i = 0; i < iterations; i++) {
			sourceContext = [MADExecutionSourceContextSnapshot snapshotForDocument: document
																	   documentURL: documentURL
																			 error: &loadError];
			if (sourceContext == nil) break;
		}
		double sourceSeconds = -[start timeIntervalSinceNow];
		if (definition == nil || sourceContext == nil) {
			provider.lastFacts = @{ @"error": MADHarnessErrorTokens(loadError) };
			return 1;
		}
		NSMutableDictionary *benchmarkFacts = [facts mutableCopy];
		benchmarkFacts[@"benchmarkIterations"] = @(iterations);
		benchmarkFacts[@"benchmarkDefinitionNanoseconds"] = @((long long)(definitionSeconds * 1e9));
		benchmarkFacts[@"benchmarkSourceContextNanoseconds"] = @((long long)(sourceSeconds * 1e9));
		benchmarkFacts[@"benchmarkDefinitionDigest"] = definition.digest ?: @"";
		benchmarkFacts[@"benchmarkSourceContextDigest"] = sourceContext.digest ?: @"";
		provider.lastFacts = [benchmarkFacts copy];
	}
	return 0;
}

#pragma mark - Test-only relative source document

/// Writes a copy of an existing classic/MADQL document whose stored SQLite
/// source is a relative filename instead of an absolute authoring path.  This
/// provides deterministic test input for the engine's real relative-source
/// resolver and Save As rebinding; it never modifies the source document.
static int MADHarnessRelativizeDocument(NSDictionary *spec, NSString *reportPath) {
	NSDictionary *request = [spec[@"relativize"] isKindOfClass: [NSDictionary class]]
		? spec[@"relativize"] : @{};
	NSString *sourcePath = MADHarnessString(request[@"source"]);
	NSString *destinationPath = MADHarnessString(request[@"destination"]);
	NSString *filename = MADHarnessString(request[@"filename"]);
	NSMutableDictionary *report = [NSMutableDictionary dictionary];
	if (sourcePath.length == 0 || destinationPath.length == 0 || filename.length == 0) {
		report[@"error"] = @"missing relativize parameters";
		MADHarnessWriteJSON(reportPath, report);
		return 2;
	}
	NSURL *sourceURL = [NSURL fileURLWithPath: sourcePath];
	NSURL *destinationURL = [NSURL fileURLWithPath: destinationPath];
	NSError *error = nil;
	MADCLIDocument *loaded = [MADCLIDocument documentWithURL: sourceURL error: &error];
	if (loaded == nil || ![loaded.document isKindOfClass: [MADHeadlessDocument class]]) {
		report[@"error"] = MADHarnessErrorTokens(error);
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	MADHeadlessDocument *document = (MADHeadlessDocument *)loaded.document;
	RptqStoreContext *context = document.storeContext;
	NSUInteger credentialCount = 0;
	for (RptqDatabase *database in [context objectsForEntity: @"RptqDatabase"]) {
		RptqDatabaseCredentals *credential = database.ownedByUser;
		if (credential == nil) continue;
		credential.host = filename;
		credential.dbname = filename.lastPathComponent;
		credential.key = [NSString stringWithFormat: @"sqlite3://%@", filename];
		credentialCount += 1;
	}
	if (credentialCount == 0) {
		report[@"error"] = @"no stored source credential";
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	[[NSFileManager defaultManager] removeItemAtURL: destinationURL error: NULL];
	error = nil;
	if (![document writeToURL: destinationURL reproducible: YES error: &error]) {
		report[@"error"] = MADHarnessErrorTokens(error);
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	report[@"ok"] = @YES;
	report[@"credentialCount"] = @(credentialCount);
	report[@"filename"] = filename;
	MADHarnessWriteJSON(reportPath, report);
	return 0;
}

#pragma mark - Test-only leaf database rebinding

/// Rebinds one reachable leaf query to another stored database of the same
/// document while leaving the database inventory, identifiers, schema tables,
/// fields and query text unchanged.  Writes a new archive; the source document
/// is never modified.  This exercises the query-to-database association that
/// the refresh planner resolves through `leaf.inDatabase`.
static int MADHarnessRebindQueryDatabase(NSDictionary *spec, NSString *reportPath) {
	NSDictionary *request = [spec[@"rebind"] isKindOfClass: [NSDictionary class]]
		? spec[@"rebind"] : @{};
	NSString *sourcePath = MADHarnessString(request[@"source"]);
	NSString *destinationPath = MADHarnessString(request[@"destination"]);
	NSString *queryName = MADHarnessString(request[@"query"]);
	NSString *targetFilename = MADHarnessString(request[@"targetSourceFilename"]);
	NSMutableDictionary *report = [NSMutableDictionary dictionary];
	if (sourcePath.length == 0 || destinationPath.length == 0 ||
		queryName.length == 0 || targetFilename.length == 0) {
		report[@"error"] = @"missing rebind parameters";
		MADHarnessWriteJSON(reportPath, report);
		return 2;
	}
	NSURL *sourceURL = [NSURL fileURLWithPath: sourcePath];
	NSURL *destinationURL = [NSURL fileURLWithPath: destinationPath];
	NSError *error = nil;
	MADCLIDocument *loaded = [MADCLIDocument documentWithURL: sourceURL error: &error];
	if (loaded == nil || ![loaded.document isKindOfClass: [MADHeadlessDocument class]]) {
		report[@"error"] = MADHarnessErrorTokens(error);
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	MADHeadlessDocument *document = (MADHeadlessDocument *)loaded.document;
	RptqStoreContext *context = document.storeContext;
	if (context == nil) {
		report[@"error"] = @"document has no store context";
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	RptqQuery *query = nil;
	for (RptqQuery *candidate in [context objectsForEntity: @"RptqQuery"]) {
		if ([candidate.name isEqualToString: queryName]) { query = candidate; break; }
	}
	if (query == nil) {
		report[@"error"] = @"query not found";
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	for (RptqQueryTable *table in query.hasQueryTables) {
		if (table.upstreamQuery != nil) {
			report[@"error"] = @"query is not a leaf";
			MADHarnessWriteJSON(reportPath, report);
			return 1;
		}
	}
	RptqDatabase *target = nil;
	BOOL ambiguous = NO;
	for (RptqDatabase *database in [context objectsForEntity: @"RptqDatabase"]) {
		RptqDatabaseCredentals *credential = database.ownedByUser;
		NSString *host = credential.host;
		NSString *dbname = credential.dbname;
		NSString *key = credential.key;
		BOOL matches = (host != nil && [host hasSuffix: targetFilename]) ||
			(dbname != nil && ([dbname isEqualToString: targetFilename] ||
							   [dbname hasSuffix: targetFilename])) ||
			(key != nil && [key hasSuffix: targetFilename]);
		if (!matches) continue;
		if (target != nil && target != database) { ambiguous = YES; break; }
		target = database;
	}
	if (ambiguous || target == nil) {
		report[@"error"] = ambiguous ? @"ambiguous target database" : @"target database not found";
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	RptqDatabase *previous = query.inDatabase;
	if (previous == nil || previous == target) {
		report[@"error"] = @"query already uses target database or has no database";
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	[query setValue: target forKey: @"inDatabase"];
	[[NSFileManager defaultManager] removeItemAtURL: destinationURL error: NULL];
	error = nil;
	if (![document writeToURL: destinationURL reproducible: YES error: &error]) {
		report[@"error"] = MADHarnessErrorTokens(error);
		MADHarnessWriteJSON(reportPath, report);
		return 1;
	}
	report[@"ok"] = @YES;
	report[@"query"] = queryName;
	report[@"queryIdentifier"] = @(query.identifier);
	report[@"previousDatabaseIdentifier"] = @(previous.identifier);
	report[@"targetDatabaseIdentifier"] = @(target.identifier);
	report[@"sameDriver"] = @(previous.databaseDriverTypeEnum == target.databaseDriverTypeEnum &&
							  [previous.databaseDriverType isEqualToString: target.databaseDriverType] &&
							  [previous.ownedByUser.driverID isEqualToString: target.ownedByUser.driverID]);
	report[@"databaseCount"] = @([[context objectsForEntity: @"RptqDatabase"] count]);
	report[@"queryCount"] = @([[context objectsForEntity: @"RptqQuery"] count]);
	MADHarnessWriteJSON(reportPath, report);
	return 0;
}

#pragma mark - Receipt v3 cache inspection and recovery modes

static NSDictionary *MADHarnessInspectionRecord(MADReceiptV3CacheInspection *inspection) {
	if (inspection == nil) return @{};
	NSString *state = @"absent";
	switch (inspection.state) {
		case MADReceiptV3CachePublicationStateAbsent: state = @"absent"; break;
		case MADReceiptV3CachePublicationStateLegacy: state = @"legacy"; break;
		case MADReceiptV3CachePublicationStateValidV3: state = @"valid_v3"; break;
		case MADReceiptV3CachePublicationStateInvalidModern: state = @"invalid_modern"; break;
	}
	return @{
		@"state": state,
		@"publicationId": inspection.publicationId ?: @"",
		@"generation": inspection.generation ?: @"",
		@"publishedAt": inspection.publishedAt ?: @"",
		@"executedAt": inspection.executedAt ?: @"",
		@"executionIdentifier": inspection.executionIdentifier ?: @"",
		@"metadataSha256": inspection.metadataSha256 ?: @"",
		@"documentRevisionSha256": inspection.documentRevisionSha256 ?: @"",
		@"receiptSha256": inspection.receiptSha256 ?: @"",
		@"failureReason": inspection.failureReason ?: @"",
		@"error": inspection.error != nil ? MADHarnessErrorTokens(inspection.error) : [NSNull null],
	};
}

static int MADHarnessRunReceiptV3Inspect(NSDictionary *spec, NSString *reportPath) {
	NSString *cachePath = MADHarnessString(spec[@"cacheDirectory"]);
	if (cachePath.length == 0) return 2;
	NSURL *cacheDirectory = [NSURL fileURLWithPath:cachePath isDirectory:YES];
	NSString *stablePath = MADHarnessString(spec[@"stableMapURL"]);
	NSURL *stableURL = stablePath.length > 0 ? [NSURL fileURLWithPath:stablePath] : nil;
	NSError *error = nil;
	MADReceiptV3CacheInspection *inspection = MADReceiptV3WriterInspectCache(cacheDirectory, stableURL, &error);
	NSMutableDictionary *report = [NSMutableDictionary dictionary];
	report[@"mode"] = @"receipt-v3-inspect";
	if (inspection != nil) report[@"inspection"] = MADHarnessInspectionRecord(inspection);
	if (error != nil) report[@"error"] = MADHarnessErrorTokens(error);
	MADHarnessWriteJSON(reportPath, report);
	return inspection != nil ? 0 : 1;
}

static int MADHarnessRunReceiptV3Recover(NSDictionary *spec, NSString *reportPath) {
	NSString *cachePath = MADHarnessString(spec[@"cacheDirectory"]);
	if (cachePath.length == 0) return 2;
	NSURL *cacheDirectory = [NSURL fileURLWithPath:cachePath isDirectory:YES];
	NSString *stablePath = MADHarnessString(spec[@"stableMapURL"]);
	NSURL *stableURL = stablePath.length > 0 ? [NSURL fileURLWithPath:stablePath] : nil;
	id<MADDocumentDataProtocol> document = nil;
	NSString *documentPath = MADHarnessString(spec[@"document"]);
	if (documentPath.length > 0) {
		NSError *openError = nil;
		MADCLIDocument *loaded = [MADCLIDocument documentWithURL:[NSURL fileURLWithPath:documentPath] error:&openError];
		if (loaded != nil) document = loaded.document;
	}
	NSData *previousManifest = nil;
	NSString *previousPath = MADHarnessString(spec[@"previousManifestPath"]);
	if (previousPath.length > 0) previousManifest = [NSData dataWithContentsOfFile:previousPath];
	NSMutableSet<NSString *> *protectedIdentifiers = [NSMutableSet set];
	NSArray *rawProtected = spec[@"protectedIdentifiers"];
	if ([rawProtected isKindOfClass:[NSArray class]]) {
		for (id value in rawProtected) {
			if ([value isKindOfClass:[NSString class]]) [protectedIdentifiers addObject:value];
		}
	}
	NSMutableArray<MADHarnessWriterRule *> *recoveryRules = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSNumber *> *recoveryCounts = [NSMutableDictionary dictionary];
	NSMutableArray<NSDictionary *> *recoveryEvents = [NSMutableArray array];
	NSArray *rawRecoveryRules = spec[@"recoveryInterlocks"];
	if ([rawRecoveryRules isKindOfClass:[NSArray class]]) {
		for (id raw in rawRecoveryRules) {
			MADHarnessWriterRule *rule = MADHarnessParseWriterRule(raw, @"file");
			if (rule != nil) [recoveryRules addObject:rule];
		}
	}
	if (recoveryRules.count > 0) {
		MADReceiptV3WriterSetRecoveryInterlock(^(NSString *stage, NSUInteger attempt) {
			(void)attempt;
			NSNumber *prior = recoveryCounts[stage] ?: @0;
			NSInteger count = prior.integerValue + 1;
			recoveryCounts[stage] = @(count);
			for (MADHarnessWriterRule *rule in recoveryRules) {
				if (rule.fired || ![rule.stage isEqualToString:stage] || count != rule.after) continue;
				rule.fired = YES;
				NSMutableDictionary *event = [@{ @"stage": stage, @"action": rule.action ?: @"",
					@"count": @(count), @"kind": @"recovery" } mutableCopy];
				if ([rule.action isEqualToString:@"touch_file"]) {
					if (rule.path.length > 0) {
						[[NSFileManager defaultManager] createFileAtPath:rule.path contents:[NSData data] attributes:nil];
					}
				} else if ([rule.action isEqualToString:@"wait_file"]) {
					if (rule.path.length > 0) {
						double limit = rule.timeout > 0 ? rule.timeout : 30.0;
						NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:limit];
						while (![[NSFileManager defaultManager] fileExistsAtPath:rule.path] &&
							   [deadline timeIntervalSinceNow] > 0) {
							MADHarnessSleepSeconds(0.01);
						}
					}
				} else if ([rule.action isEqualToString:@"sleep"]) {
					MADHarnessSleepSeconds(rule.timeout > 0 ? rule.timeout : 0.1);
				}
				[recoveryEvents addObject:[event copy]];
			}
		});
	}
	NSError *error = nil;
	MADReceiptV3RecoveryResult *result = nil;
	BOOL ok = MADReceiptV3WriterRecoverCache(cacheDirectory, stableURL, document,
		previousManifest, protectedIdentifiers.count > 0 ? protectedIdentifiers : nil, &result, &error);
	if (recoveryRules.count > 0) MADReceiptV3WriterSetRecoveryInterlock(nil);
	NSMutableDictionary *report = [NSMutableDictionary dictionary];
	report[@"mode"] = @"receipt-v3-recover";
	report[@"interlockEvents"] = [recoveryEvents copy];
	report[@"ok"] = @(ok);
	if (result != nil) {
		report[@"reconciled"] = @(result.reconciled);
		report[@"warnings"] = result.warnings ?: @[];
		if (result.inspection != nil) report[@"inspection"] = MADHarnessInspectionRecord(result.inspection);
		if (result.error != nil) report[@"resultError"] = MADHarnessErrorTokens(result.error);
	}
	if (error != nil) report[@"error"] = MADHarnessErrorTokens(error);
	MADHarnessWriteJSON(reportPath, report);
	return ok ? 0 : 1;
}

#pragma mark - Persistent staging lifecycle session (test-only)

static NSDictionary *MADHarnessStagingDiagnosticsRecord(void) {
	NSDictionary<NSString *, NSNumber *> *active = MADPublicationActiveStageRegistrationsForTesting() ?: @{};
	NSUInteger total = 0;
	for (NSNumber *count in active.allValues) total += count.unsignedIntegerValue;
	return @{
		@"activeStageRegistrations": active,
		@"activeStageTotal": @(total),
		@"protectedGenerations": MADPublicationProtectedGenerationsForTesting() ?: @[],
	};
}

static NSDictionary *MADHarnessStagingDocumentRecord(id document) {
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	record[@"documentPath"] = @"";
	if ([document respondsToSelector:@selector(fileURL)]) {
		NSURL *url = [(id)document fileURL];
		if (url.path.length > 0) record[@"documentPath"] = url.path;
	}
	NSURL *stable = nil;
	if ([document respondsToSelector:@selector(urlDataTableCache)]) {
		stable = [(id)document urlDataTableCache];
	}
	record[@"stableMapURL"] = stable.path ?: @"";
	record[@"cacheDirectory"] = stable.URLByDeletingLastPathComponent.path ?: @"";
	MADDocumentExecution *execution = MADReceiptV3WriterExecutionForDocument(document);
	if (execution == nil) {
		record[@"executionAvailable"] = @NO;
		return [record copy];
	}
	record[@"executionAvailable"] = @YES;
	MADDataResult *root = execution.currentResult;
	record[@"rootGeneration"] = root.identifier ?: @"";
	record[@"rootRowCount"] = @(root.numberOfRows);
	record[@"rootRowFile"] = root.rowDatabaseURL.lastPathComponent ?: @"";
	record[@"rootMapFile"] = root.columnMapURL.lastPathComponent ?: @"";
	MADDataResult *pending = execution.pendingResult;
	record[@"pendingGeneration"] = pending.identifier ?: @"";
	NSMutableDictionary *nodes = [NSMutableDictionary dictionary];
	for (NSNumber *key in execution.nodeResults) {
		MADDataResult *node = execution.nodeResults[key];
		nodes[key.stringValue] = @{
			@"generation": node.identifier ?: @"",
			@"rowCount": @(node.numberOfRows),
			@"rowFile": node.rowDatabaseURL.lastPathComponent ?: @"",
			@"mapFile": node.columnMapURL.lastPathComponent ?: @"",
		};
	}
	record[@"nodes"] = [nodes copy];
	record[@"publicationLoadState"] = @(execution.publicationLoadState);
	record[@"manifest"] = execution.currentPublicationManifest ?: [NSNull null];
	return [record copy];
}

static BOOL MADHarnessStagingWriteLine(id object) {
	NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
	if (data == nil) return NO;
	if (fwrite(data.bytes, 1, data.length, stdout) != data.length) return NO;
	if (fputc('\n', stdout) == EOF) return NO;
	fflush(stdout);
	return YES;
}

static int MADHarnessRunStagingSession(MADHarnessProvider *provider, NSDictionary *spec) {
	(void)spec;
	provider.collectAttachedDocuments = NO;
	NSMutableDictionary<NSString *, MADCLIDocument *> *documents = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, MADPublicationPin *> *pins = [NSMutableDictionary dictionary];
	const size_t capacity = 1u << 20;
	char *buffer = calloc(capacity, 1);
	if (buffer == NULL) return 1;
	int status = 0;
	BOOL finished = NO;
	while (!finished && fgets(buffer, (int)capacity, stdin) != NULL) {
		NSString *line = [NSString stringWithUTF8String:buffer];
		if (line.length == 0) continue;
		id parsed = MADCLIStrictJSONObjectFromData([line dataUsingEncoding:NSUTF8StringEncoding], NULL);
		NSMutableDictionary *response = [NSMutableDictionary dictionary];
		if (![parsed isKindOfClass:[NSDictionary class]]) {
			response[@"ok"] = @NO;
			response[@"error"] = @"malformed_command";
			MADHarnessStagingWriteLine([response copy]);
			continue;
		}
		NSDictionary *request = parsed;
		NSString *cmd = MADHarnessString(request[@"cmd"]) ?: @"";
		response[@"cmd"] = cmd;
		response[@"ok"] = @NO;
		@try {
			if ([cmd isEqualToString:@"open"]) {
				NSString *path = MADHarnessString(request[@"path"]) ?: @"";
				NSString *docId = MADHarnessString(request[@"id"]) ?: path;
				if (path.length == 0 || docId.length == 0) {
					response[@"error"] = @"missing_path_or_id";
				} else {
					NSDictionary *writer = nil;
					if ([request objectForKey:@"writer"] != nil) {
						id rawWriter = request[@"writer"];
						writer = [rawWriter isKindOfClass:[NSDictionary class]] ? rawWriter : nil;
					} else {
						id rawWriter = provider.spec[@"writer"];
						writer = [rawWriter isKindOfClass:[NSDictionary class]] ? rawWriter : nil;
					}
					[provider configureWriterDictionary:writer];
					NSError *openError = nil;
					NSURL *url = [NSURL fileURLWithPath:path];
					MADCLIDocument *document = [MADCLIDocument documentWithURL:url error:&openError];
					if (document == nil) {
						response[@"error"] = MADHarnessErrorTokens(openError);
					} else {
						MADCLIAttachReceiptV3WriterConfiguration(provider, document.document, url);
						documents[docId] = document;
						response[@"ok"] = @YES;
						response[@"document"] = MADHarnessStagingDocumentRecord(document.document);
					}
				}
			} else if ([cmd isEqualToString:@"refresh"]) {
				NSString *docId = MADHarnessString(request[@"doc"]) ?: @"";
				MADCLIDocument *document = documents[docId];
				if (document == nil) {
					response[@"error"] = @"unknown_document";
				} else {
					NSUInteger writersBefore = provider.writerResults.count;
					NSUInteger capturesBefore = provider.captureRecords.count;
					NSError *refreshError = nil;
					BOOL refreshed = [document refreshWithCredentials:nil sourceCredentials:nil error:&refreshError];
					response[@"ok"] = @(refreshed);
					if (!refreshed) response[@"error"] = MADHarnessErrorTokens(refreshError);
					if (provider.writerResults.count > writersBefore) {
						response[@"writerResult"] = provider.writerResults.lastObject;
					}
					if (provider.captureRecords.count > capturesBefore) {
						response[@"capture"] = provider.captureRecords.lastObject;
					}
					response[@"document"] = MADHarnessStagingDocumentRecord(document.document);
					response[@"diagnostics"] = MADHarnessStagingDiagnosticsRecord();
				}
			} else if ([cmd isEqualToString:@"diagnostics"]) {
				response[@"ok"] = @YES;
				response[@"diagnostics"] = MADHarnessStagingDiagnosticsRecord();
			} else if ([cmd isEqualToString:@"stage-begin"]) {
				NSString *cachePath = MADHarnessString(request[@"cache"]) ?: @"";
				NSString *generation = MADHarnessString(request[@"generation"]) ?: @"";
				if (cachePath.length == 0 || generation.length == 0) {
					response[@"error"] = @"missing_stage_fields";
				} else {
					NSError *leaseError = nil;
					BOOL begun = MADPublicationBeginStaging([NSURL fileURLWithPath:cachePath isDirectory:YES],
															generation, &leaseError);
					response[@"ok"] = @(begun);
					if (!begun) response[@"error"] = MADHarnessErrorTokens(leaseError);
					NSString *marker = [cachePath stringByAppendingPathComponent:
						[@".mad-stage-" stringByAppendingString:generation]];
					response[@"markerExists"] = @([[NSFileManager defaultManager] fileExistsAtPath:marker]);
					response[@"diagnostics"] = MADHarnessStagingDiagnosticsRecord();
				}
			} else if ([cmd isEqualToString:@"stage-end"]) {
				NSString *cachePath = MADHarnessString(request[@"cache"]) ?: @"";
				NSString *generation = MADHarnessString(request[@"generation"]) ?: @"";
				if (cachePath.length == 0 || generation.length == 0) {
					response[@"error"] = @"missing_stage_fields";
				} else {
					MADPublicationEndStaging([NSURL fileURLWithPath:cachePath isDirectory:YES], generation);
					response[@"ok"] = @YES;
					NSString *marker = [cachePath stringByAppendingPathComponent:
						[@".mad-stage-" stringByAppendingString:generation]];
					response[@"markerExists"] = @([[NSFileManager defaultManager] fileExistsAtPath:marker]);
					response[@"diagnostics"] = MADHarnessStagingDiagnosticsRecord();
				}
			} else if ([cmd isEqualToString:@"pin"]) {
				NSString *cachePath = MADHarnessString(request[@"cache"]) ?: @"";
				NSString *generation = MADHarnessString(request[@"generation"]) ?: @"";
				NSString *pinId = MADHarnessString(request[@"id"]) ?: generation;
				if (cachePath.length == 0 || generation.length == 0 || pinId.length == 0) {
					response[@"error"] = @"missing_pin_fields";
				} else {
					NSError *pinError = nil;
					MADPublicationPin *pin = [MADPublicationPin pinGeneration:generation
															  inCacheDirectory:[NSURL fileURLWithPath:cachePath isDirectory:YES]
																 alreadyLocked:NO error:&pinError];
					if (pin == nil) {
						response[@"error"] = MADHarnessErrorTokens(pinError);
					} else {
						pins[pinId] = pin;
						response[@"ok"] = @YES;
						response[@"pinMarkerPath"] = pin.markerPath ?: @"";
						response[@"diagnostics"] = MADHarnessStagingDiagnosticsRecord();
					}
				}
			} else if ([cmd isEqualToString:@"release-pin"]) {
				NSString *pinId = MADHarnessString(request[@"id"]) ?: @"";
				MADPublicationPin *pin = pins[pinId];
				if (pin == nil) {
					response[@"error"] = @"unknown_pin";
				} else {
					[pin releasePin];
					[pins removeObjectForKey:pinId];
					response[@"ok"] = @YES;
					response[@"diagnostics"] = MADHarnessStagingDiagnosticsRecord();
				}
			} else if ([cmd isEqualToString:@"recover"]) {
				NSString *cachePath = MADHarnessString(request[@"cache"]) ?: @"";
				NSString *stablePath = MADHarnessString(request[@"stableMap"]) ?: @"";
				NSString *docId = MADHarnessString(request[@"doc"]) ?: @"";
				MADCLIDocument *document = docId.length > 0 ? documents[docId] : nil;
				if (cachePath.length == 0) {
					response[@"error"] = @"missing_cache";
				} else {
					NSData *previous = nil;
					NSString *previousPath = MADHarnessString(request[@"previousManifestPath"]) ?: @"";
					if (previousPath.length > 0) previous = [NSData dataWithContentsOfFile:previousPath];
					NSError *recoveryError = nil;
					MADReceiptV3RecoveryResult *recovery = nil;
					BOOL ok = MADReceiptV3WriterRecoverCache([NSURL fileURLWithPath:cachePath isDirectory:YES],
						stablePath.length > 0 ? [NSURL fileURLWithPath:stablePath] : nil,
						document.document, previous, nil, &recovery, &recoveryError);
					response[@"ok"] = @(ok);
					if (recovery != nil) {
						response[@"reconciled"] = @(recovery.reconciled);
						response[@"warnings"] = recovery.warnings ?: @[];
						if (recovery.inspection != nil) {
							response[@"inspection"] = MADHarnessInspectionRecord(recovery.inspection);
						}
						if (recovery.error != nil) response[@"resultError"] = MADHarnessErrorTokens(recovery.error);
					}
					if (recoveryError != nil) response[@"error"] = MADHarnessErrorTokens(recoveryError);
				}
			} else if ([cmd isEqualToString:@"close"]) {
				NSString *docId = MADHarnessString(request[@"doc"]) ?: @"";
				MADCLIDocument *document = documents[docId];
				if (document == nil) {
					response[@"error"] = @"unknown_document";
				} else {
					MADDocumentExecution *execution = MADReceiptV3WriterExecutionForDocument(document.document);
					[execution clearInstalledResult];
					[documents removeObjectForKey:docId];
					document = nil;
					response[@"ok"] = @YES;
				}
			} else if ([cmd isEqualToString:@"quit"]) {
				for (MADPublicationPin *pin in pins.allValues) [pin releasePin];
				[pins removeAllObjects];
				[documents removeAllObjects];
				response[@"ok"] = @YES;
				finished = YES;
			} else {
				response[@"error"] = @"unknown_command";
			}
		} @catch (NSException *exception) {
			response[@"ok"] = @NO;
			response[@"error"] = exception.reason ?: exception.name ?: @"exception";
		}
		if (cmd.length == 0 && finished) break;
		MADHarnessStagingWriteLine([response copy]);
		if (finished) break;
	}
	free(buffer);
	return status;
}

#pragma mark - Entry point

#pragma mark - R1.0D5 verified rendering harness (test-only)

@interface MADReportFormatter (MADHarnessLayoutIdentity)
- (NSString *)layoutDependencyDigest;
@end

static void MADHarnessSetEnvironment(const char *name, NSString * _Nullable value) {
#if defined(_WIN32)
	_putenv_s(name, value.length > 0 ? value.UTF8String : "");
#else
	if (value.length > 0) setenv(name, value.UTF8String, 1);
	else unsetenv(name);
#endif
}

static BOOL MADHarnessRunBarrier(NSDictionary * _Nullable barrier) {
	if (![barrier isKindOfClass:[NSDictionary class]]) return YES;
	NSString *ready = MADHarnessString(barrier[@"ready"]);
	if (ready.length > 0) {
		[[NSFileManager defaultManager] createFileAtPath:ready contents:[NSData data] attributes:nil];
	}
	NSString *go = MADHarnessString(barrier[@"go"]);
	if (go.length == 0) return YES;
	double timeout = [barrier[@"timeout"] isKindOfClass:[NSNumber class]]
		? [barrier[@"timeout"] doubleValue] : 60.0;
	double started = MADHarnessMonotonicSeconds();
	while (![[NSFileManager defaultManager] fileExistsAtPath:go]) {
		if (MADHarnessMonotonicSeconds() - started > timeout) return NO;
		MADHarnessSleepSeconds(0.02);
	}
	return YES;
}

static NSUInteger MADHarnessCountTemporaryEntries(NSString *prefix) {
	NSString *temporary = NSTemporaryDirectory();
	if (temporary.length == 0) return 0;
	NSArray<NSString *> *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:temporary error:NULL] ?: @[];
	NSUInteger count = 0;
	for (NSString *name in items) {
		if ([name hasPrefix:prefix]) count++;
	}
	return count;
}

#if !defined(_WIN32)
static NSUInteger MADHarnessOpenFDCount(void) {
	const char *dirPath = "/dev/fd";
	DIR *dir = opendir(dirPath);
#if !defined(__APPLE__)
	if (dir == NULL) {
		dirPath = "/proc/self/fd";
		dir = opendir(dirPath);
	}
#endif
	if (dir == NULL) return 0;
	NSUInteger count = 0;
	struct dirent *entry = NULL;
	while ((entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.') continue;
		count++;
	}
	closedir(dir);
	return count > 0 ? count - 1 : 0;
}
#else
static NSUInteger MADHarnessOpenFDCount(void) { return 0; }
#endif

static NSDictionary *MADHarnessIdentityRecord(MADVerifiedEntryIdentity * _Nullable identity) {
	if (identity == nil) return @{};
	return @{
		@"queryIdentifier": identity.queryIdentifier ?: @"",
		@"generation": identity.generation ?: @"",
		@"rowFileSha256": identity.rowFileSha256 ?: [NSNull null],
		@"rowFileBytes": @(identity.rowFileBytes),
		@"columnMapSha256": identity.columnMapSha256 ?: [NSNull null],
		@"columnMapBytes": @(identity.columnMapBytes),
		@"publicationId": identity.publicationId ?: [NSNull null],
		@"metadataSha256": identity.metadataSha256 ?: [NSNull null],
		@"rowStorageFormat": identity.rowStorageFormat ?: [NSNull null],
		@"rowStorageVersion": @(identity.rowStorageVersion),
		@"requiredCapabilities": identity.requiredCapabilities ?: @[],
		@"columnContractTokens": identity.columnContractTokens ?: @[],
		@"parameterDeclarationDigest": identity.parameterDeclarationDigest ?: [NSNull null],
		@"parameterValueFingerprintDigest": identity.parameterValueFingerprintDigest ?: [NSNull null],
		@"verificationClass": identity.verificationClass ?: @"",
	};
}

static NSDictionary *MADHarnessPageRecord(MADReportPageRepresentation *page, NSUInteger pageIndex) {
	NSMutableArray *sections = [NSMutableArray array];
	for (MADReportSectionRepresentation *section in [page allSections]) {
		NSString *typeName = NSStringFromMADDocumentSectionType(section.type) ?: @"";
		if ([typeName hasPrefix:@"MADDocumentSectionType"]) {
			typeName = [typeName substringFromIndex:@"MADDocumentSectionType".length];
		}
		NSMutableArray *rows = [NSMutableArray array];
		for (MADReportSectionRowsRepresentation *row in [section allRows]) {
			NSMutableArray *lines = [NSMutableArray array];
			for (MADReportLineRepresentation *line in [row allLines]) {
				CGRect frame = line.frame;
				[lines addObject:@{
					@"kind": [line label] ?: @"",
					@"text": [line text] ?: @"",
					@"elementType": @((NSInteger)line.elementType),
					@"frame": @[ @(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height) ],
				}];
			}
			[rows addObject:lines];
		}
		[sections addObject:@{
			@"type": @((NSInteger)section.type),
			@"typeName": typeName,
			@"groupLevel": @(section.groupLevel),
			@"visible": @(section.isVisibile),
			@"rows": rows,
		}];
	}
	return @{ @"index": @(pageIndex), @"sections": sections };
}

static NSArray<NSNumber *> *MADHarnessPageIndices(id _Nullable raw, NSUInteger pageCount) {
	NSMutableArray<NSNumber *> *indices = [NSMutableArray array];
	if ([raw isKindOfClass:[NSArray class]]) {
		for (id item in (NSArray *)raw) {
			if ([item isKindOfClass:[NSNumber class]]) [indices addObject:@([(NSNumber *)item unsignedIntegerValue])];
		}
		return indices;
	}
	NSString *token = MADHarnessString(raw) ?: @"all";
	if ([token isEqualToString:@"none"]) return @[];
	if ([token isEqualToString:@"firstlast"]) {
		if (pageCount > 0) [indices addObject:@0];
		if (pageCount > 1) [indices addObject:@(pageCount - 1)];
		return indices;
	}
	for (NSUInteger i = 0; i < pageCount; i++) [indices addObject:@(i)];
	return indices;
}

static void MADHarnessApplyDefinitionMutation(NSString *mutation,
											  id<MADDocumentDataProtocol> document,
											  NSDictionary *renderSpec) {
	if (mutation.length == 0 || [mutation isEqualToString:@"none"]) return;
	RptqStoreContext *context = document.storeContext;
	if (context == nil) return;
	NSArray *elements = [[context objectsForEntity:@"RptqDocumentElement"] sortedArrayUsingComparator:
		^NSComparisonResult(RptqDocumentElement *a, RptqDocumentElement *b) {
			if (a.identifier < b.identifier) return NSOrderedAscending;
			if (a.identifier > b.identifier) return NSOrderedDescending;
			return NSOrderedSame;
		}];
	RptqDocumentElement *element = elements.firstObject;
	if (element == nil) return;
	if ([mutation isEqualToString:@"font"]) {
		element.fontname = @"Courier";
		element.fontsize = 17;
	} else if ([mutation isEqualToString:@"geometry"]) {
		double height = [renderSpec[@"geometryHeight"] isKindOfClass:[NSNumber class]]
			? [renderSpec[@"geometryHeight"] doubleValue] : 8.0;
		[element setSizeHeight:(float)height];
	} else if ([mutation isEqualToString:@"locale"]) {
		RptqNumericFormat *format = (RptqNumericFormat *)[context insertObjectForEntity:
			NSStringFromClass([RptqNumericFormat class]) identifier:0];
		format.enabled = YES;
		format.decimalCount = 2;
		[format setValue:@"fr_FR" forKey:@"locale"];
		element.numericFormat = format;
	}
	[context markObjectChanged:element];
}

#if defined(__APPLE__)
@interface MADHarnessPrintRenderer : MADPrintPageRenderer
@property (nonatomic) NSUInteger actualBuildEntries;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *buildPageSequence;
@end
@implementation MADHarnessPrintRenderer
- (MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger)pageIndex
										  context:(CGContextRef)ctx
									   inPageRect:(CGRect)pageRect
											 error:(NSError * __autoreleasing *)error {
	if (self.renderError == nil) self.actualBuildEntries++;
	[self.buildPageSequence addObject:@(pageIndex)];
	return [super buildPageAtIndex:pageIndex context:ctx inPageRect:pageRect error:error];
}
@end
#endif

static NSDictionary *MADHarnessRunRenderOperation(NSDictionary *docSpec,
												  NSDictionary *renderSpec,
												  MADHarnessProvider *provider) {
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	NSMutableDictionary *bindingRecord = [NSMutableDictionary dictionary];
	NSMutableDictionary *timings = [NSMutableDictionary dictionary];
	record[@"binding"] = bindingRecord;
	record[@"timings"] = timings;
	NSString *docPath = MADHarnessString(docSpec[@"document"]);
	NSURL *docURL = docPath.length > 0 ? [NSURL fileURLWithPath:docPath] : nil;
	NSString *queryIdentifier = MADHarnessString(renderSpec[@"queryIdentifier"]) ?: @"0";
	NSString *bindingQueryIdentifier = MADHarnessString(renderSpec[@"bindingQueryIdentifier"]) ?: queryIdentifier;
	NSString *requestedGeneration = MADHarnessString(renderSpec[@"requestedGeneration"]);
	BOOL preview = [renderSpec[@"preview"] boolValue];
	NSString *tracePath = MADHarnessString(renderSpec[@"layoutTrace"]);
	NSNumber *cancelAfterNumber = [renderSpec[@"cancelAfterRows"] isKindOfClass:[NSNumber class]]
		? renderSpec[@"cancelAfterRows"] : nil;
	BOOL installCancellation = [renderSpec[@"installCancellation"] boolValue] || cancelAfterNumber != nil;
	BOOL unboundRender = [renderSpec[@"unbound"] boolValue];
	BOOL failLayoutRebuild = [renderSpec[@"failLayoutRebuild"] boolValue];
	record[@"unbound"] = @(unboundRender);
	record[@"queryIdentifier"] = queryIdentifier;
	record[@"preview"] = @(preview);
	record[@"requestedGeneration"] = requestedGeneration ?: (id)[NSNull null];
	double operationStart = MADHarnessMonotonicSeconds();
	MADHeadlessDocument *document = nil;
	MADVerifiedResultDelivery *delivery = nil;
	MADVerifiedRenderBinding *binding = nil;
	MADReportExportCancellation *cancelToken = nil;
	BOOL tokenPushed = NO;
	BOOL didSetTrace = tracePath.length > 0;
	BOOL didSetCancel = cancelAfterNumber != nil;
	if (didSetTrace) MADHarnessSetEnvironment("MAD_TEST_LAYOUT_TRACE_FILE", tracePath);
	if (didSetCancel) MADHarnessSetEnvironment("MAD_TEST_LAYOUT_CANCEL_AFTER",
		[NSString stringWithFormat:@"%@", cancelAfterNumber]);
	if (failLayoutRebuild) MADHarnessSetEnvironment("MAD_TEST_LAYOUT_FAIL_REBUILD", @"1");
	@try {
		if (docURL == nil) {
			record[@"stage"] = @"document_missing";
			record[@"error"] = MADHarnessErrorTokens([NSError errorWithDomain:MADHarnessErrorDomain code:20
				userInfo:@{ NSLocalizedDescriptionKey: @"The render specification has no document." }]);
		} else {
			NSError *error = nil;
			double t0 = MADHarnessMonotonicSeconds();
			document = [MADHeadlessDocument documentWithContentsOfURL:docURL error:&error];
			timings[@"openDocumentMicros"] = @((MADHarnessMonotonicSeconds() - t0) * 1e6);
			if (document == nil) {
				record[@"stage"] = @"open_document";
				record[@"error"] = MADHarnessErrorTokens(error);
			}
		}
		if (document != nil && unboundRender) {
			[document resetCache];
		}
		if (document != nil && !unboundRender) {
			NSError *error = nil;
			double t0 = MADHarnessMonotonicSeconds();
			delivery = [provider verifiedDeliveryForDocumentAtURL:docURL error:&error];
			timings[@"openDeliveryMicros"] = @((MADHarnessMonotonicSeconds() - t0) * 1e6);
			if (delivery == nil) {
				record[@"stage"] = @"open_delivery";
				record[@"error"] = MADHarnessErrorTokens(error);
			}
		}
		if (document != nil && delivery != nil && !unboundRender) {
			NSDictionary *bindingSpec = [docSpec[@"binding"] isKindOfClass:[NSDictionary class]] ? docSpec[@"binding"] : @{};
			id normalized = [bindingSpec[@"normalizedParameterValues"] isKindOfClass:[NSDictionary class]]
				? bindingSpec[@"normalizedParameterValues"] : nil;
			NSError *error = nil;
			if (![delivery bindToDocumentAtURL:docURL document:document normalizedParameterValues:normalized error:&error]) {
				record[@"stage"] = @"bind_document";
				record[@"error"] = MADHarnessErrorTokens(error);
			}
		}
		RptqQuery *query = nil;
		if (document != nil && delivery != nil && !unboundRender) {
			NSError *error = nil;
			if (![queryIdentifier isEqualToString:@"0"]) {
				query = (RptqQuery *)[document.storeContext objectForEntity:NSStringFromClass([RptqQuery class])
																  identifier:queryIdentifier.longLongValue];
				if (query == nil) {
					record[@"stage"] = @"resolve_query";
					record[@"error"] = MADHarnessErrorTokens([NSError errorWithDomain:MADHarnessErrorDomain code:21
						userInfo:@{ NSLocalizedDescriptionKey: @"The requested render query does not exist." }]);
				}
			}
			if (record[@"error"] == nil && requestedGeneration != nil &&
				![delivery validateRequestedGeneration:requestedGeneration
									 forQueryIdentifier:queryIdentifier error:&error]) {
				record[@"stage"] = @"validate_generation";
				record[@"error"] = MADHarnessErrorTokens(error);
			}
		}
		if (document != nil && delivery != nil && record[@"error"] == nil && !unboundRender) {
			if (installCancellation) {
				cancelToken = [[MADReportExportCancellation alloc] init];
				[MADReportExportCancellation pushCurrentCancellation:cancelToken];
				tokenPushed = YES;
			}
			NSError *error = nil;
			RptqQuery *bindingQuery = query;
			if (![bindingQueryIdentifier isEqualToString:queryIdentifier]) {
				bindingQuery = nil;
				if (![bindingQueryIdentifier isEqualToString:@"0"]) {
					bindingQuery = (RptqQuery *)[document.storeContext objectForEntity:NSStringFromClass([RptqQuery class])
																			 identifier:bindingQueryIdentifier.longLongValue];
					if (bindingQuery == nil) {
						record[@"stage"] = @"resolve_binding_query";
						record[@"error"] = MADHarnessErrorTokens([NSError errorWithDomain:MADHarnessErrorDomain code:24
							userInfo:@{ NSLocalizedDescriptionKey: @"The requested binding query does not exist." }]);
					}
				}
			}
			double tBind0 = MADHarnessMonotonicSeconds();
			if (record[@"error"] == nil) {
				binding = [delivery newRenderBindingForQueryIdentifier:bindingQueryIdentifier
															 document:document
																query:([bindingQueryIdentifier isEqualToString:@"0"] ? nil : bindingQuery)
																error:&error];
			}
			timings[@"bindMicros"] = @((MADHarnessMonotonicSeconds() - tBind0) * 1e6);
			if (binding == nil) {
				record[@"stage"] = @"new_render_binding";
				record[@"error"] = MADHarnessErrorTokens(error);
			} else {
				bindingRecord[@"queryIdentifier"] = binding.queryIdentifier ?: @"";
				bindingRecord[@"generation"] = binding.generation ?: @"";
				bindingRecord[@"publicationId"] = binding.publicationId ?: @"";
				bindingRecord[@"metadataSha256"] = binding.metadataSha256 ?: @"";
				bindingRecord[@"verificationClass"] = binding.verificationClass ?: @"";
				NSMutableArray *entries = [NSMutableArray array];
				for (MADVerifiedEntryIdentity *identity in binding.consumedEntryIdentities) {
					[entries addObject:MADHarnessIdentityRecord(identity)];
				}
				bindingRecord[@"consumedEntries"] = entries;
				bindingRecord[@"consumeView"] = MADHarnessViewRecord(binding.consumeView, nil);
				bindingRecord[@"isActiveAfterBind"] = @(binding.isActive);
				record[@"handleTotalsAfterBind"] = MADHarnessTotals(delivery.handle);
				if ([renderSpec[@"exercisePins"] boolValue] &&
					[document conformsToProtocol:@protocol(MADDocumentRenderProtocol)]) {
					id<MADDocumentRenderProtocol> renderDoc = (id<MADDocumentRenderProtocol>)document;
					if ([renderDoc respondsToSelector:@selector(pinRenderResult:)] &&
						[renderDoc respondsToSelector:@selector(unpinRenderResult)] &&
						[renderDoc respondsToSelector:@selector(isRenderResultExplicitlyPinned)] &&
						[renderDoc respondsToSelector:@selector(pinnedRenderResult)]) {
						MADDataResult *pinned = [renderDoc pinnedRenderResult];
						[renderDoc pinRenderResult:pinned];
						BOOL explicitAfterPin = [renderDoc isRenderResultExplicitlyPinned];
						BOOL pinnedIsVerified = pinned != nil && [renderDoc pinnedRenderResult] == pinned;
						[renderDoc unpinRenderResult];
						BOOL explicitAfterUnpin = [renderDoc isRenderResultExplicitlyPinned];
						BOOL resultStillVerified = pinned != nil && [renderDoc pinnedRenderResult] == pinned;
						[renderDoc pinRenderResult:pinned];
						bindingRecord[@"exercisePins"] = @{
							@"hasPinnedResult": @(pinned != nil),
							@"pinnedIsVerified": @(pinnedIsVerified),
							@"explicitAfterPin": @(explicitAfterPin),
							@"explicitAfterUnpin": @(explicitAfterUnpin),
							@"resultStillVerified": @(resultStillVerified),
							@"explicitLeftPinned": @([renderDoc isRenderResultExplicitlyPinned]),
						};
						record[@"handleTotalsAfterPins"] = MADHarnessTotals(delivery.handle);
					}
				}
			}
		}
		if (document != nil && delivery != nil && binding != nil && record[@"error"] == nil && !unboundRender) {
			if (!MADHarnessRunBarrier(renderSpec[@"barrierAfterBind"])) {
				record[@"stage"] = @"barrier_after_bind";
				record[@"error"] = MADHarnessErrorTokens([NSError errorWithDomain:MADHarnessErrorDomain code:22
					userInfo:@{ NSLocalizedDescriptionKey: @"The render barrier timed out." }]);
			}
		}
		if (document != nil && record[@"error"] == nil && (binding != nil || unboundRender)) {
			MADHarnessApplyDefinitionMutation(MADHarnessString(renderSpec[@"mutateDefinition"]), document, renderSpec);
			if (MADHarnessString(renderSpec[@"mutateDefinition"]).length > 0 &&
				![MADHarnessString(renderSpec[@"mutateDefinition"]) isEqualToString:@"none"]) {
				record[@"mutatedDefinition"] = MADHarnessString(renderSpec[@"mutateDefinition"]);
			}
			document.renderQueryIdentifier = [queryIdentifier isEqualToString:@"0"] ? 0 : queryIdentifier.longLongValue;
			MADReportFormatter *formatter = document.reportFormatter;
			CGRect bounds = [MADReportPageBuilder pageBoundsForDocument:document];
			if ([renderSpec[@"pageSize"] isKindOfClass:[NSArray class]]) {
				NSArray *size = renderSpec[@"pageSize"];
				if (size.count >= 2) bounds = CGRectMake(0, 0, [size[0] doubleValue], [size[1] doubleValue]);
			}
			CGRect trimBox = CGRectInset(bounds, 1.0, 1.0);
			MADReportPageBuilder *previewBuilder = nil;
			double formatStart = MADHarnessMonotonicSeconds();
			if (preview) {
				NSError *prepareError = nil;
				previewBuilder = [MADReportPageBuilder builderForDocument:document error:&prepareError];
				if (previewBuilder == nil && prepareError != nil) {
					record[@"stage"] = @"prepare_preview";
					record[@"error"] = MADHarnessErrorTokens(prepareError);
				}
			} else {
				RptqQuery *sortQuery = query;
				if (sortQuery == nil) {
					RptqDocument *model = document.activeDocumentModel;
					sortQuery = model.rootQuery ?: model.defaultDatabase.defaultQuery;
				}
				if (sortQuery != nil) {
					MADDataResult *pinned = [document pinnedRenderResult];
					MADDataTableFast *renderTable = pinned != nil ? pinned.dataTable : document.dataTable;
					if (renderTable != nil) {
						MADDatabase *sortDatabase = [formatter databaseForQuery:sortQuery] ?: document.database;
						[renderTable sortUsingDescriptors:[sortQuery sortDescriptorsForDatabase:sortDatabase]];
					}
				}
				formatter.layoutSize = bounds.size;
				if ([renderSpec[@"formatterOptions"] isKindOfClass:[NSNumber class]] &&
					[document conformsToProtocol:@protocol(MADDocumentRenderProtocol)]) {
					MADReportFormatterOptions opts = (MADReportFormatterOptions)
						[renderSpec[@"formatterOptions"] unsignedIntegerValue];
					MADReportFormatter *replacement = [[MADReportFormatter alloc] initWithDocument:document options:opts];
					if (replacement != nil) {
						document.reportFormatter = replacement;
						formatter = replacement;
					}
				}
				if ([renderSpec[@"margins"] isKindOfClass:[NSArray class]]) {
					NSArray *margins = renderSpec[@"margins"];
					if (margins.count >= 4) {
						CGFloat top = [margins[0] doubleValue], left = [margins[1] doubleValue];
						CGFloat bottom = [margins[2] doubleValue], right = [margins[3] doubleValue];
						CGRect printable = CGRectMake(bounds.origin.x + left, bounds.origin.y + top,
													  bounds.size.width - left - right,
													  bounds.size.height - top - bottom);
						[formatter setMarginUsingPrintableRect:printable];
					}
				} else {
					[formatter setMarginUsingPrintableRect:trimBox];
				}
				formatter.didRefresh = NO;
				[formatter format:bounds.size contentChanged:NO];
			}
			timings[@"formatMicros"] = @((MADHarnessMonotonicSeconds() - formatStart) * 1e6);
			record[@"layoutDigest"] = [formatter layoutDependencyDigest] ?: @"";
			record[@"numberOfGroups"] = @(formatter.numberOfGroups);
			record[@"pageCount"] = @(formatter.numberOfPages);
			if (formatter.renderError != nil) {
				record[@"formatterError"] = MADHarnessErrorTokens(formatter.renderError);
			}
			if (previewBuilder == nil && formatter.renderError == nil) {
				if (!MADHarnessRunBarrier(renderSpec[@"barrierBeforePages"])) {
					record[@"stage"] = @"barrier_before_pages";
					record[@"error"] = MADHarnessErrorTokens([NSError errorWithDomain:MADHarnessErrorDomain code:23
						userInfo:@{ NSLocalizedDescriptionKey: @"The page barrier timed out." }]);
				}
			}
			if (record[@"error"] == nil && record[@"formatterError"] == nil) {
				MADReportPageBuilder *builder = previewBuilder ?: [[MADReportPageBuilder alloc] initWithDataSource:document];
				NSArray<NSNumber *> *pageIndices = MADHarnessPageIndices(renderSpec[@"pages"], formatter.numberOfPages);
				BOOL omitPages = [renderSpec[@"omitPages"] boolValue];
				NSMutableArray *pages = [NSMutableArray array];
				NSError *pageError = nil;
				double pagesStart = MADHarnessMonotonicSeconds();
				for (NSNumber *pageIndex in pageIndices) {
					@autoreleasepool {
						NSError *oneError = nil;
						MADReportPageRepresentation *page = [builder buildPageAtIndex:pageIndex.unsignedIntegerValue
																		   inPageRect:trimBox
																				 draw:NULL
																				error:&oneError];
						if (page == nil) {
							pageError = oneError ?: [NSError errorWithDomain:MADReportRenderErrorDomain
																		code:MADReportRenderErrorPageBuildFailed
																	userInfo:@{ NSLocalizedDescriptionKey: @"The page could not be built." }];
							break;
						}
						if (!omitPages) [pages addObject:MADHarnessPageRecord(page, pageIndex.unsignedIntegerValue)];
					}
				}
				timings[@"pagesMicros"] = @((MADHarnessMonotonicSeconds() - pagesStart) * 1e6);
				record[@"pagesRequested"] = pageIndices;
				record[@"pages"] = pages;
				if (pageError != nil) record[@"pageError"] = MADHarnessErrorTokens(pageError);
				if (previewBuilder != nil) [previewBuilder restoreDocumentRenderState];
			}
			id printModeSpec = renderSpec[@"printMode"];
			if ([printModeSpec isKindOfClass:[NSDictionary class]] ||
				([printModeSpec isKindOfClass:[NSNumber class]] && [printModeSpec boolValue])) {
				NSDictionary *printSpec = [printModeSpec isKindOfClass:[NSDictionary class]]
					? printModeSpec : @{};
				NSMutableDictionary *printRecord = [NSMutableDictionary dictionary];
#if defined(__APPLE__)
				MADHarnessPrintRenderer *renderer = [[MADHarnessPrintRenderer alloc] initWithDataSource:document];
				renderer.buildPageSequence = [NSMutableArray array];
				NSUInteger printPages = [printSpec[@"pages"] isKindOfClass:[NSNumber class]]
					? [printSpec[@"pages"] unsignedIntegerValue]
					: MIN(formatter.numberOfPages, (NSUInteger)4);
				NSInteger invalidateAfter = [printSpec[@"invalidateAfter"] isKindOfClass:[NSNumber class]]
					? [printSpec[@"invalidateAfter"] integerValue] : -1;
				size_t width = (size_t)MAX(bounds.size.width, 1.0);
				size_t height = (size_t)MAX(bounds.size.height, 1.0);
				size_t bytesPerRow = width * 4;
				unsigned char *bitmap = calloc(height, bytesPerRow);
				CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
				CGContextRef ctx = bitmap != NULL ? CGBitmapContextCreate(bitmap, width, height, 8,
					bytesPerRow, colorSpace, kCGImageAlphaPremultipliedLast) : NULL;
				if (colorSpace != NULL) CGColorSpaceRelease(colorSpace);
				NSGraphicsContext *graphics = ctx != NULL
					? [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO] : nil;
				NSMutableArray *draws = [NSMutableArray array];
				if (graphics != nil && renderer != nil) {
					[NSGraphicsContext saveGraphicsState];
					[NSGraphicsContext setCurrentContext:graphics];
					for (NSUInteger pageIndex = 0; pageIndex < printPages; pageIndex++) {
						if (invalidateAfter >= 0 && (NSInteger)pageIndex == invalidateAfter) {
							[delivery.handle invalidateWithReason:@"harness_print_late_failure"];
						}
						[renderer drawPageAtIndex:(NSInteger)pageIndex inRect:trimBox];
						NSMutableDictionary *drawRecord = [NSMutableDictionary dictionary];
						drawRecord[@"pageIndex"] = @(pageIndex);
						drawRecord[@"errorAfter"] = renderer.renderError != nil
							? MADHarnessErrorTokens(renderer.renderError) : [NSNull null];
						drawRecord[@"pageRecorded"] = @([renderer.textRepresentation pageIndex:pageIndex] != nil);
						[draws addObject:drawRecord];
					}
					[NSGraphicsContext restoreGraphicsState];
				}
				if (ctx != NULL) CGContextRelease(ctx);
				free(bitmap);
				printRecord[@"draws"] = draws;
				printRecord[@"buildPageSequence"] = renderer.buildPageSequence ?: @[];
				printRecord[@"actualBuildEntries"] = @(renderer.actualBuildEntries);
				printRecord[@"renderError"] = renderer.renderError != nil
					? MADHarnessErrorTokens(renderer.renderError) : [NSNull null];
				printRecord[@"page0Recorded"] = @([renderer.textRepresentation pageIndex:0] != nil);
				printRecord[@"page1Recorded"] = @([renderer.textRepresentation pageIndex:1] != nil);
				printRecord[@"page2Recorded"] = @([renderer.textRepresentation pageIndex:2] != nil);
#else
				printRecord[@"unsupported"] = @"MADPrintPageRenderer is Apple-only";
#endif
				record[@"print"] = printRecord;
			}
			NSError *dsFailure = nil;
			if ([document respondsToSelector:@selector(verifiedRenderFailure)]) {
				dsFailure = [(id<MADVerifiedRenderHostInspection>)document verifiedRenderFailure];
			}
			if (dsFailure != nil) record[@"verifiedRenderFailure"] = MADHarnessErrorTokens(dsFailure);
			if (formatter.renderError != nil) record[@"formatterError"] = MADHarnessErrorTokens(formatter.renderError);
			if (binding != nil) {
				NSError *revalidateError = nil;
				BOOL revalidated = [binding revalidateWithError:&revalidateError];
				bindingRecord[@"revalidated"] = @(revalidated);
				if (!revalidated) bindingRecord[@"revalidateError"] = MADHarnessErrorTokens(revalidateError);
				bindingRecord[@"isActiveBeforeClose"] = @(binding.isActive);
				if (binding.failureError != nil) bindingRecord[@"failureError"] = MADHarnessErrorTokens(binding.failureError);
				record[@"handleBeforeClose"] = [provider handleRecordForIndex:0];
			}
		}
	} @catch (NSException *exception) {
		record[@"exception"] = @{ @"name": exception.name ?: @"", @"reason": exception.reason ?: @"" };
	}
	if (tokenPushed) [MADReportExportCancellation popCurrentCancellation];
	if (didSetTrace) MADHarnessSetEnvironment("MAD_TEST_LAYOUT_TRACE_FILE", nil);
	if (didSetCancel) MADHarnessSetEnvironment("MAD_TEST_LAYOUT_CANCEL_AFTER", nil);
	if (failLayoutRebuild) MADHarnessSetEnvironment("MAD_TEST_LAYOUT_FAIL_REBUILD", nil);
	if (binding != nil) {
		[binding unbind];
		bindingRecord[@"isActiveAfterUnbind"] = @(binding.isActive);
	}
	if (delivery != nil) {
		NSError *closeError = nil;
		BOOL closed = [delivery closeWithError:&closeError];
		record[@"deliveryClosed"] = @(closed);
		if (closeError != nil) record[@"deliveryCloseError"] = MADHarnessErrorTokens(closeError);
	}
	record[@"handleAfterClose"] = [provider handleRecordForIndex:0];
	if (tracePath.length > 0) {
		NSString *trace = [NSString stringWithContentsOfFile:tracePath encoding:NSUTF8StringEncoding error:NULL];
		if (trace != nil) {
			NSMutableArray *lines = [NSMutableArray array];
			NSCharacterSet *newlines = [NSCharacterSet newlineCharacterSet];
			for (NSString *line in [trace componentsSeparatedByString:@"\n"]) {
				// Windows CRT text mode may write CRLF; expose identical events.
				NSString *trimmed = [line stringByTrimmingCharactersInSet:newlines];
				if (trimmed.length > 0) [lines addObject:trimmed];
			}
			record[@"layoutTrace"] = lines;
		}
	}
	timings[@"totalMicros"] = @((MADHarnessMonotonicSeconds() - operationStart) * 1e6);
	record[@"maxRSSKiB"] = @(MADHarnessMaxRSSKiB());
	BOOL failed = record[@"error"] != nil || record[@"formatterError"] != nil ||
		record[@"pageError"] != nil || record[@"verifiedRenderFailure"] != nil ||
		record[@"exception"] != nil || (!unboundRender && (bindingRecord[@"revalidated"] == nil ||
		![bindingRecord[@"revalidated"] boolValue]));
	record[@"ok"] = failed ? @NO : @YES;
	return [record copy];
}

#pragma mark - Render authority sequence (R1.0D5 corrective)

static NSDictionary *MADHarnessRenderMetrics(MADHarnessProvider *provider);

static NSDictionary *MADHarnessAuthorityNullError(id _Nullable error) {
	return error != nil ? MADHarnessErrorTokens((NSError *)error) : [NSNull null];
}

static NSArray<NSString *> *MADHarnessAuthorityReadTrace(NSString *path) {
	NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
	NSMutableArray *lines = [NSMutableArray array];
	NSCharacterSet *newlines = [NSCharacterSet newlineCharacterSet];
	for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
		NSString *trimmed = [line stringByTrimmingCharactersInSet:newlines];
		if (trimmed.length > 0) [lines addObject:trimmed];
	}
	return lines;
}

static NSDictionary *MADHarnessAuthorityFormatStep(MADReportFormatter *formatter, CGSize size,
												   BOOL contentChanged, NSString *tracePath) {
	if (tracePath.length > 0) {
		[[NSFileManager defaultManager] createFileAtPath:tracePath contents:nil attributes:nil];
		MADHarnessSetEnvironment("MAD_TEST_LAYOUT_TRACE_FILE", tracePath);
	}
	[formatter format:size contentChanged:contentChanged];
	if (tracePath.length > 0) MADHarnessSetEnvironment("MAD_TEST_LAYOUT_TRACE_FILE", nil);
	return @{
		@"ok": (formatter.renderError == nil) ? @YES : @NO,
		@"error": MADHarnessAuthorityNullError(formatter.renderError),
		@"pageCount": @(formatter.numberOfPages),
		@"digest": [formatter layoutDependencyDigest] ?: @"",
		@"trace": MADHarnessAuthorityReadTrace(tracePath),
	};
}

static NSDictionary *MADHarnessAuthorityReadPage(MADReportPageBuilder *builder,
												 MADReportFormatter *formatter,
												 NSUInteger pageIndex, CGRect trimBox) {
	NSError *error = nil;
	MADReportPageRepresentation *page = nil;
	@try {
		page = [builder buildPageAtIndex:pageIndex inPageRect:trimBox draw:NULL error:&error];
	} @catch (NSException *exception) {
		error = [NSError errorWithDomain:@"MADHarness" code:90
								userInfo:@{ NSLocalizedDescriptionKey: exception.reason ?: exception.name ?: @"exception" }];
	}
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	record[@"pageIndex"] = @(pageIndex);
	record[@"pageReturned"] = (page != nil) ? @YES : @NO;
	record[@"ok"] = (page != nil && error == nil) ? @YES : @NO;
	record[@"error"] = MADHarnessAuthorityNullError(error);
	record[@"formatterError"] = MADHarnessAuthorityNullError(formatter.renderError);
	if (page != nil) record[@"page"] = MADHarnessPageRecord(page, pageIndex);
	return [record copy];
}

static NSDictionary *MADHarnessAuthorityDirectRead(MADReportFormatter *formatter,
												   MADReportPageBuilder *builder,
												   NSUInteger pageIndex, CGRect trimBox) {
	NSArray *validated = [formatter validatedLayoutForPage:pageIndex error:NULL];
	NSArray<NSNumber *> *rowIDs = [formatter rowIDsForPage:pageIndex];
	MADReportPageRepresentation *nullErrorPage = nil;
	@try {
		nullErrorPage = [builder buildPageAtIndex:pageIndex inPageRect:trimBox draw:NULL error:NULL];
	} @catch (NSException *exception) {
		nullErrorPage = nil;
	}
	return @{
		@"pageIndex": @(pageIndex),
		@"validatedLayoutNil": (validated == nil) ? @YES : @NO,
		@"validatedLayoutCount": @(validated.count),
		@"rowIDsNil": (rowIDs == nil) ? @YES : @NO,
		@"rowIDsCount": @(rowIDs.count),
		@"builderNullErrorPageNil": (nullErrorPage == nil) ? @YES : @NO,
		@"formatterError": MADHarnessAuthorityNullError(formatter.renderError),
	};
}

static MADDataTableFast * _Nullable MADHarnessAuthorityBuildOrdinaryTable(MADDataTableFast *source,
																		  NSError * _Nullable * _Nullable outError) {
	if (source == nil) return nil;
	NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[@"mad-authority-ordinary-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:(NSUInteger)(source.hash ?: 424242)
													cacheDirectory:[NSURL fileURLWithPath:dir isDirectory:YES]];
	NSMutableArray <MADDataColumn *> *columns = [NSMutableArray array];
	for (NSString *key in source.columnKeys) {
		MADDataColumn *original = source.columns[key];
		if (original == nil) continue;
		MADDataColumn *copy = [[MADDataColumn alloc] initWithIdentifier:original.identifier];
		copy.fieldName = original.fieldName;
		copy.type = original.type;
		copy.nativeType = original.nativeType;
		copy.dataLength = original.dataLength;
		copy.dataPercision = original.dataPercision;
		copy.primaryKey = original.primaryKey;
		copy.notNull = original.notNull;
		copy.autoIncrement = original.autoIncrement;
		copy.caption = original.caption;
		[table addColumn:copy];
		[columns addObject:copy];
	}
	[table beginBulkInsert];
	for (NSUInteger rowIndex = 0; rowIndex < 2; rowIndex++) {
		NSMutableArray *row = [NSMutableArray array];
		for (MADDataColumn *column in columns) {
			NSString *name = (column.fieldName ?: column.identifier ?: @"").lowercaseString;
			id value = nil;
			if ([name containsString:@"region"]) {
				value = @"Z9";
			} else if ([name containsString:@"entry_id"] || [name containsString:@"sale_id"] ||
					   [name containsString:@"_id"] || [name hasSuffix:@"id"]) {
				value = @(9001 + (NSInteger)rowIndex);
			} else if ([name containsString:@"amount"]) {
				value = @"999.99";
			} else if ([name containsString:@"qty"]) {
				value = @0;
			} else if ([name containsString:@"note"] || [name containsString:@"label"]) {
				value = @"ordinary-row";
			} else {
				switch (column.type) {
					case MADDataTypeInteger:
					case MADDataTypeLong:
					case MADDataTypeLongLong:
					case MADDataTypeShort:
					case MADDataTypeInt24:
					case MADDataTypeYear:
					case MADDataTypeBit:
						value = @1;
						break;
					case MADDataTypeDecimal:
						value = @"0.00";
						break;
					case MADDataTypeFloat:
					case MADDataTypeDouble:
						value = @1.5;
						break;
					case MADDataTypeImage:
					case MADDataTypeBlob:
						value = [NSData data];
						break;
					default:
						value = @"ordinary";
						break;
				}
			}
			[row addObject:value ?: [NSNull null]];
		}
		NSError *rowError = nil;
		if (![table addRow:row error:&rowError]) {
			if (outError != NULL) *outError = rowError;
			return nil;
		}
	}
	[table endBulkInsert];
	if (table.storageError != nil) {
		if (outError != NULL) *outError = table.storageError;
		return nil;
	}
	return table;
}

#if defined(__APPLE__)
static NSDictionary *MADHarnessAuthorityPrintDraw(MADHarnessPrintRenderer *renderer, CGRect trimBox, NSUInteger pageIndex) {
	size_t width = (size_t)MAX(trimBox.size.width, 1.0);
	size_t height = (size_t)MAX(trimBox.size.height, 1.0);
	size_t bytesPerRow = width * 4;
	unsigned char *bitmap = calloc(height, bytesPerRow);
	CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
	CGContextRef ctx = bitmap != NULL ? CGBitmapContextCreate(bitmap, width, height, 8,
		bytesPerRow, colorSpace, kCGImageAlphaPremultipliedLast) : NULL;
	if (colorSpace != NULL) CGColorSpaceRelease(colorSpace);
	if (ctx == NULL || bitmap == NULL) {
		if (ctx != NULL) CGContextRelease(ctx);
		free(bitmap);
		return @{ @"pageIndex": @(pageIndex), @"drawUnavailable": @YES };
	}
	NSGraphicsContext *graphics = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
	if (graphics != nil) {
		[NSGraphicsContext saveGraphicsState];
		[NSGraphicsContext setCurrentContext:graphics];
		[renderer drawPageAtIndex:(NSInteger)pageIndex inRect:trimBox];
		[NSGraphicsContext restoreGraphicsState];
	}
	NSDictionary *record = @{
		@"pageIndex": @(pageIndex),
		@"drawUnavailable": @NO,
		@"pageRecorded": ([renderer.textRepresentation pageIndex:pageIndex] != nil) ? @YES : @NO,
		@"errorAfter": MADHarnessAuthorityNullError(renderer.renderError),
	};
	CGContextRelease(ctx);
	free(bitmap);
	return record;
}
#endif

static NSDictionary *MADHarnessAuthorityBindingInfo(MADVerifiedRenderBinding * _Nullable binding) {
	if (binding == nil) return @{ @"active": @NO };
	NSMutableArray *entries = [NSMutableArray array];
	for (MADVerifiedEntryIdentity *identity in binding.consumedEntryIdentities) {
		[entries addObject:identity.queryIdentifier ?: @""];
	}
	return @{
		@"queryIdentifier": binding.queryIdentifier ?: @"",
		@"generation": binding.generation ?: @"",
		@"publicationId": binding.publicationId ?: @"",
		@"isActive": binding.isActive ? @YES : @NO,
		@"consumedEntries": [entries copy],
	};
}

static NSDictionary *MADHarnessAuthorityCurrentBinding(id document) {
	MADVerifiedRenderBinding *binding = MADVerifiedRenderBindingForObject(document);
	if (binding == nil) return @{ @"present": @NO };
	return @{
		@"present": @YES,
		@"queryIdentifier": binding.queryIdentifier ?: @"",
		@"generation": binding.generation ?: @"",
		@"isActive": binding.isActive ? @YES : @NO,
	};
}

static void MADHarnessAuthoritySortRenderTable(MADHeadlessDocument *document, MADReportFormatter *formatter) {
	NSInteger queryIdentifier = (NSInteger)document.renderQueryIdentifier;
	RptqDocument *model = document.activeDocumentModel;
	RptqQuery *sortQuery = nil;
	if (queryIdentifier != 0) {
		sortQuery = (RptqQuery *)[document.storeContext objectForEntity:NSStringFromClass([RptqQuery class])
															 identifier:queryIdentifier];
	} else {
		sortQuery = model.rootQuery ?: model.defaultDatabase.defaultQuery;
	}
	MADDataResult *pinned = [document pinnedRenderResult];
	MADDataTableFast *renderTable = pinned != nil ? pinned.dataTable : document.dataTable;
	if (sortQuery == nil || renderTable == nil) return;
	MADDatabase *sortDatabase = [formatter databaseForQuery:sortQuery] ?: document.database;
	[renderTable sortUsingDescriptors:[sortQuery sortDescriptorsForDatabase:sortDatabase]];
}

static int MADHarnessRunRenderAuthority(NSDictionary *spec, MADHarnessProvider *provider, NSString *reportPath) {
	(void)reportPath;
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	MADHeadlessDocument *document = nil;
	MADVerifiedResultDelivery *deliveryA = nil;
	MADVerifiedResultDelivery *deliveryB = nil;
	MADVerifiedRenderBinding *bindingA = nil;
	MADVerifiedRenderBinding *bindingB = nil;
	MADVerifiedRenderBinding *bindingB2 = nil;
	MADVerifiedRenderBinding *bindingA2 = nil;
	MADReportPageBuilder *builder = nil;
	MADReportFormatter *formatter = nil;
	MADDataResult *ordinaryResult = nil;
	MADCLIDocument *publisher = nil;
#if defined(__APPLE__)
	MADHarnessPrintRenderer *printRenderer = nil;
#endif
	@try {
		NSString *docPath = MADHarnessString(spec[@"document"]);
		NSURL *docURL = docPath.length > 0 ? [NSURL fileURLWithPath:docPath] : nil;
		NSString *caseDir = docPath.stringByDeletingLastPathComponent ?: @"";
		NSError *error = nil;
		document = docURL != nil ? [MADHeadlessDocument documentWithContentsOfURL:docURL error:&error] : nil;
		if (document == nil) {
			record[@"openError"] = MADHarnessAuthorityNullError(error);
		} else {
			deliveryA = [provider verifiedDeliveryForDocumentAtURL:docURL error:&error];
			if (deliveryA == nil) {
				record[@"openDeliveryAError"] = MADHarnessAuthorityNullError(error);
			} else if (![deliveryA bindToDocumentAtURL:docURL document:document normalizedParameterValues:nil error:&error]) {
				record[@"bindDeliveryAError"] = MADHarnessAuthorityNullError(error);
			}
			if (deliveryA != nil && record[@"bindDeliveryAError"] == nil) {
				bindingA = [deliveryA newRenderBindingForQueryIdentifier:@"0" document:document query:nil error:&error];
				record[@"bindingA"] = MADHarnessAuthorityBindingInfo(bindingA);
				if (bindingA == nil) record[@"bindingAError"] = MADHarnessAuthorityNullError(error);
			}
		}
		if (bindingA != nil) {
			CGRect bounds = [MADReportPageBuilder pageBoundsForDocument:document];
			NSDictionary *renderSpec = [spec[@"render"] isKindOfClass:[NSDictionary class]] ? spec[@"render"] : @{};
			if ([renderSpec[@"pageSize"] isKindOfClass:[NSArray class]]) {
				NSArray *size = renderSpec[@"pageSize"];
				if (size.count >= 2) bounds = CGRectMake(0, 0, [size[0] doubleValue], [size[1] doubleValue]);
			}
			CGRect trimBox = CGRectInset(bounds, 1.0, 1.0);
			formatter = document.reportFormatter;
			formatter.layoutSize = bounds.size;
			[formatter setMarginUsingPrintableRect:trimBox];
			formatter.didRefresh = NO;
			builder = [[MADReportPageBuilder alloc] initWithDataSource:document];
#if defined(__APPLE__)
			printRenderer = [[MADHarnessPrintRenderer alloc] initWithDataSource:document];
			printRenderer.buildPageSequence = [NSMutableArray array];
#endif
MADHarnessAuthoritySortRenderTable(document, formatter);
						record[@"formatA"] = MADHarnessAuthorityFormatStep(formatter, bounds.size, YES,
				[caseDir stringByAppendingPathComponent:@"authority-trace-A.tsv"]);
			NSUInteger pageCountA = formatter.numberOfPages;
			NSUInteger lastA = pageCountA > 0 ? pageCountA - 1 : 0;
			record[@"pageCountA"] = @(pageCountA);
			record[@"readAFirst"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
			record[@"readALast"] = MADHarnessAuthorityReadPage(builder, formatter, lastA, trimBox);
#if defined(__APPLE__)
			record[@"printAHealthy"] = MADHarnessAuthorityPrintDraw(printRenderer, trimBox, 0);
#endif
			MADDataResult *verifiedResult = [(id <MADDocumentRenderProtocol>)document pinnedRenderResult];
			MADDataTableFast *verifiedTable = verifiedResult.dataTable;
			[bindingA unbind];
			bindingA = nil;
			record[@"currentBindingAfterUnbindA"] = MADHarnessAuthorityCurrentBinding(document);
			NSError *ordinaryError = nil;
			MADDataTableFast *ordinaryTable = MADHarnessAuthorityBuildOrdinaryTable(verifiedTable, &ordinaryError);
			if (ordinaryTable == nil) {
				record[@"ordinaryError"] = MADHarnessAuthorityNullError(ordinaryError);
			} else {
				ordinaryResult = [MADDataResult resultWithDataTable:ordinaryTable columnMapURL:nil];
				[(id <MADDocumentRenderProtocol>)document pinRenderResult:ordinaryResult];
			}
			record[@"ordinaryResultPresent"] = (ordinaryResult != nil) ? @YES : @NO;
			record[@"ordinaryResultIsCurrent"] = (document.pinnedRenderResult == ordinaryResult) ? @YES : @NO;
			record[@"readAFirstStaleUnbound"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
			record[@"readALastStaleUnbound"] = MADHarnessAuthorityReadPage(builder, formatter, lastA, trimBox);
			record[@"directStaleUnbound"] = MADHarnessAuthorityDirectRead(formatter, builder, lastA, trimBox);
#if defined(__APPLE__)
			record[@"printStaleUnbound"] = MADHarnessAuthorityPrintDraw(printRenderer, trimBox, lastA);
			record[@"printRendererErrorAfterUnbind"] = MADHarnessAuthorityNullError(printRenderer.renderError);
			record[@"printBuildSequence"] = [printRenderer.buildPageSequence copy] ?: @[];
#endif
			[provider configureWriterDictionary:spec[@"writer"]];
			NSString *swapFrom = MADHarnessString(spec[@"sourceSwapFrom"]);
			NSString *swapTo = MADHarnessString(spec[@"sourceSwapTo"]);
			if (swapFrom.length > 0 && swapTo.length > 0) {
				NSFileManager *fm = [NSFileManager defaultManager];
				if ([fm fileExistsAtPath:swapTo]) [fm removeItemAtPath:swapTo error:NULL];
				NSError *copyError = nil;
				BOOL copied = [fm copyItemAtPath:swapFrom toPath:swapTo error:&copyError];
				record[@"sourceSwap"] = @{ @"ok": @(copied), @"error": MADHarnessAuthorityNullError(copyError) };
			}
			publisher = docURL != nil ? [MADCLIDocument documentWithURL:docURL error:&error] : nil;
			if (publisher != nil) {
				MADCLIAttachReceiptV3WriterConfiguration(provider, publisher.document, docURL);
				NSError *refreshError = nil;
				BOOL refreshed = [publisher refreshWithCredentials:nil error:&refreshError];
				record[@"publishB"] = @{
					@"ok": @(refreshed),
					@"error": MADHarnessAuthorityNullError(refreshError),
					@"writerResult": provider.writerResults.lastObject ?: [NSNull null],
				};
			} else {
				record[@"publishB"] = @{ @"ok": @NO, @"error": @"publisher document open failed" };
			}
			publisher = nil;

			NSError *deliveryBError = nil;
			deliveryB = [provider verifiedDeliveryForDocumentAtURL:docURL error:&deliveryBError];
			record[@"deliveryBOpenError"] = MADHarnessAuthorityNullError(deliveryBError);
			if (deliveryB != nil) {
				NSError *bindBError = nil;
				BOOL boundB = [deliveryB bindToDocumentAtURL:docURL document:document
									 normalizedParameterValues:nil error:&bindBError];
				record[@"deliveryBBindError"] = MADHarnessAuthorityNullError(bindBError);
				if (boundB) {
					bindingB = [deliveryB newRenderBindingForQueryIdentifier:@"0" document:document query:nil error:&bindBError];
				}
				record[@"bindingB"] = MADHarnessAuthorityBindingInfo(bindingB);
				if (bindingB == nil) record[@"bindingBError"] = MADHarnessAuthorityNullError(bindBError);
			}
		}
		if (bindingB != nil) {
			CGRect bounds = formatter.page.layoutSize.width > 0
				? CGRectMake(0, 0, formatter.page.layoutSize.width, formatter.page.layoutSize.height)
				: [MADReportPageBuilder pageBoundsForDocument:document];
			CGRect trimBox = CGRectInset(bounds, 1.0, 1.0);
			NSUInteger lastA = formatter.numberOfPages > 0 ? formatter.numberOfPages - 1 : 0;
			record[@"currentBindingWithB"] = MADHarnessAuthorityCurrentBinding(document);
			record[@"readAFirstStaleBindingB"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
			record[@"readALastStaleBindingB"] = MADHarnessAuthorityReadPage(builder, formatter, lastA, trimBox);
			record[@"directStaleBindingB"] = MADHarnessAuthorityDirectRead(formatter, builder, lastA, trimBox);

MADHarnessAuthoritySortRenderTable(document, formatter);
						record[@"formatB"] = MADHarnessAuthorityFormatStep(formatter, bounds.size, NO,
				[caseDir stringByAppendingPathComponent:@"authority-trace-B.tsv"]);
			NSUInteger pageCountB = formatter.numberOfPages;
			NSUInteger lastB = pageCountB > 0 ? pageCountB - 1 : 0;
			record[@"pageCountB"] = @(pageCountB);
			record[@"readBFirst"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
			record[@"readBLast"] = MADHarnessAuthorityReadPage(builder, formatter, lastB, trimBox);

MADHarnessAuthoritySortRenderTable(document, formatter);
						record[@"formatBWarm"] = MADHarnessAuthorityFormatStep(formatter, bounds.size, NO,
				[caseDir stringByAppendingPathComponent:@"authority-trace-B-warm.tsv"]);
			record[@"readBFirstWarm"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);

			[bindingB unbind];
			bindingB = nil;
			record[@"currentBindingAfterUnbindB"] = MADHarnessAuthorityCurrentBinding(document);
			record[@"ordinaryRestoredAfterUnbindB"] = (document.pinnedRenderResult == ordinaryResult) ? @YES : @NO;
MADHarnessAuthoritySortRenderTable(document, formatter);
						record[@"formatOrdinary"] = MADHarnessAuthorityFormatStep(formatter, bounds.size, NO,
				[caseDir stringByAppendingPathComponent:@"authority-trace-ordinary.tsv"]);
			NSUInteger ordinaryPages = formatter.numberOfPages;
			record[@"ordinaryPageCount"] = @(ordinaryPages);
			if (ordinaryPages > 0) {
				record[@"readOrdinaryFirst"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
				record[@"readOrdinaryLast"] = MADHarnessAuthorityReadPage(builder, formatter, ordinaryPages - 1, trimBox);
			}

			NSError *bindingB2Error = nil;
			bindingB2 = [deliveryB newRenderBindingForQueryIdentifier:@"0" document:document query:nil error:&bindingB2Error];
			record[@"bindingB2"] = MADHarnessAuthorityBindingInfo(bindingB2);
			if (bindingB2 == nil) record[@"bindingB2Error"] = MADHarnessAuthorityNullError(bindingB2Error);
		}
		if (bindingB2 != nil) {
			CGRect bounds = CGRectMake(0, 0, formatter.page.layoutSize.width, formatter.page.layoutSize.height);
			CGRect trimBox = CGRectInset(bounds, 1.0, 1.0);
			NSUInteger ordinaryLast = formatter.numberOfPages > 0 ? (NSUInteger)formatter.numberOfPages - 1 : 0;
			record[@"readOrdinaryFirstStaleBindingB2"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
			record[@"readOrdinaryLastStaleBindingB2"] = MADHarnessAuthorityReadPage(builder, formatter, ordinaryLast, trimBox);
			record[@"directStaleBindingB2"] = MADHarnessAuthorityDirectRead(formatter, builder, ordinaryLast, trimBox);
MADHarnessAuthoritySortRenderTable(document, formatter);
						record[@"formatB2"] = MADHarnessAuthorityFormatStep(formatter, bounds.size, NO,
				[caseDir stringByAppendingPathComponent:@"authority-trace-B2.tsv"]);
			record[@"readB2First"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
			record[@"readB2Last"] = MADHarnessAuthorityReadPage(builder, formatter,
				formatter.numberOfPages > 0 ? (NSUInteger)formatter.numberOfPages - 1 : 0, trimBox);
			[bindingB2 unbind];
			bindingB2 = nil;
		}
		if (deliveryA != nil && formatter != nil) {
			NSError *bindingA2Error = nil;
			bindingA2 = [deliveryA newRenderBindingForQueryIdentifier:@"0" document:document query:nil error:&bindingA2Error];
			record[@"bindingA2"] = MADHarnessAuthorityBindingInfo(bindingA2);
			if (bindingA2 == nil) record[@"bindingA2Error"] = MADHarnessAuthorityNullError(bindingA2Error);
			if (bindingA2 != nil) {
				CGRect bounds = CGRectMake(0, 0, formatter.page.layoutSize.width, formatter.page.layoutSize.height);
				CGRect trimBox = CGRectInset(bounds, 1.0, 1.0);
MADHarnessAuthoritySortRenderTable(document, formatter);
							record[@"formatA2"] = MADHarnessAuthorityFormatStep(formatter, bounds.size, NO,
					[caseDir stringByAppendingPathComponent:@"authority-trace-A2.tsv"]);
				record[@"readA2First"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
				[deliveryA.handle invalidateWithReason:@"harness_authority_handle_close"];
				record[@"readA2AfterHandleClose"] = MADHarnessAuthorityReadPage(builder, formatter, 0, trimBox);
				record[@"directAfterHandleClose"] = MADHarnessAuthorityDirectRead(formatter, builder, 0, trimBox);
				[bindingA2 unbind];
				bindingA2 = nil;
			}
		}
	} @catch (NSException *exception) {
		record[@"exception"] = @{ @"name": exception.name ?: @"", @"reason": exception.reason ?: @"" };
	}
	if (bindingA != nil) [bindingA unbind];
	if (bindingB != nil) [bindingB unbind];
	if (bindingB2 != nil) [bindingB2 unbind];
	if (bindingA2 != nil) [bindingA2 unbind];
	record[@"bindingAfterCleanup"] = MADHarnessAuthorityCurrentBinding(document);
	if (deliveryA != nil) [deliveryA closeWithError:NULL];
	if (deliveryB != nil) [deliveryB closeWithError:NULL];
	record[@"metricsAfter"] = MADHarnessRenderMetrics(provider);
	record[@"ok"] = (record[@"exception"] == nil && record[@"openDeliveryAError"] == nil &&
					  record[@"bindingAError"] == nil && record[@"openError"] == nil) ? @YES : @NO;
	provider.mode = @"render-authority";
	provider.modeReport = [record copy];
	provider.exitStatus = [record[@"ok"] boolValue] ? 0 : 1;
	[provider writeReport];
	return provider.exitStatus;
}

static NSDictionary *MADHarnessRenderMetrics(MADHarnessProvider *provider) {
	(void)provider;
	return @{
		@"maxRSSKiB": @(MADHarnessMaxRSSKiB()),
		@"openFDs": @(MADHarnessOpenFDCount()),
		@"tempRenderDirs": @(MADHarnessCountTemporaryEntries(@"mad-report-")),
		@"snapshotDirs": @(MADHarnessCountTemporaryEntries(@"mad-verified-")),
	};
}

static int MADHarnessRunRenderMode(NSDictionary *spec, MADHarnessProvider *provider, NSString *reportPath) {
	(void)reportPath;
	NSDictionary *renderSpec = [spec[@"render"] isKindOfClass:[NSDictionary class]] ? spec[@"render"] : @{};
	NSDictionary *result = MADHarnessRunRenderOperation(spec, renderSpec, provider);
	provider.mode = @"render";
	provider.modeReport = result;
	provider.exitStatus = [result[@"ok"] boolValue] ? 0 : 1;
	[provider writeReport];
	return provider.exitStatus;
}

static int MADHarnessRunRenderSession(NSDictionary *spec, MADHarnessProvider *provider, NSString *reportPath) {
	(void)reportPath;
	NSDictionary *documents = [spec[@"documents"] isKindOfClass:[NSDictionary class]] ? spec[@"documents"] : @{};
	NSMutableArray *steps = [NSMutableArray array];
	char *buffer = (char *)malloc(1 << 20);
	if (buffer == NULL) return 1;
	while (fgets(buffer, 1 << 20, stdin) != NULL) {
		@autoreleasepool {
			NSString *line = [NSString stringWithUTF8String:buffer] ?: @"";
			line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
			if (line.length == 0) continue;
			id parsed = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
														options:0 error:NULL];
			if (![parsed isKindOfClass:[NSDictionary class]]) {
				NSDictionary *error = @{ @"ok": @NO, @"error": @"malformed request" };
				NSData *data = [NSJSONSerialization dataWithJSONObject:error options:0 error:NULL];
				fwrite(data.bytes, 1, data.length, stdout); fputc('\n', stdout); fflush(stdout);
				continue;
			}
			NSDictionary *request = (NSDictionary *)parsed;
			NSString *command = MADHarnessString(request[@"cmd"]) ?: @"";
			if ([command isEqualToString:@"quit"]) {
				NSDictionary *response = @{ @"ok": @YES };
				NSData *data = [NSJSONSerialization dataWithJSONObject:response options:0 error:NULL];
				fwrite(data.bytes, 1, data.length, stdout); fputc('\n', stdout); fflush(stdout);
				break;
			}
			NSMutableDictionary *response = [NSMutableDictionary dictionary];
			NSMutableDictionary *lastStep = nil;
			@autoreleasepool {
				if (![command isEqualToString:@"render"]) {
					response[@"ok"] = @NO;
					response[@"error"] = @"unknown command";
				} else {
					NSString *docName = MADHarnessString(request[@"document"]) ?: @"";
					NSDictionary *docSpec = [documents[docName] isKindOfClass:[NSDictionary class]] ? documents[docName] : nil;
					if (docSpec == nil) {
						response[@"ok"] = @NO;
						response[@"error"] = @"unknown document";
					} else {
						MADHarnessProvider *sessionProvider = [[MADHarnessProvider alloc] init];
						sessionProvider.spec = docSpec;
						sessionProvider.mode = @"render-session-step";
						[sessionProvider installInterlocksFromSpec];
						NSDictionary *renderSpec = [request[@"render"] isKindOfClass:[NSDictionary class]] ? request[@"render"] : @{};
						double started = MADHarnessMonotonicSeconds();
						NSDictionary *result = MADHarnessRunRenderOperation(docSpec, renderSpec, sessionProvider);
						double elapsed = MADHarnessMonotonicSeconds() - started;
						[sessionProvider clearInterlocks];
						NSDictionary *metrics = MADHarnessRenderMetrics(sessionProvider);
						NSMutableDictionary *step = [NSMutableDictionary dictionary];
						step[@"document"] = docName;
						step[@"render"] = result;
						step[@"wallSeconds"] = @(elapsed);
						step[@"metrics"] = metrics;
						lastStep = step;
						[steps addObject:step];
						response[@"ok"] = result[@"ok"];
						response[@"render"] = result;
						response[@"metrics"] = metrics;
						response[@"wallSeconds"] = @(elapsed);
					}
				}
			}
			if (lastStep != nil) {
				NSDictionary *drained = MADHarnessRenderMetrics(provider);
				lastStep[@"metricsAfterRelease"] = drained;
				response[@"metricsAfterRelease"] = drained;
			}
			NSData *data = [NSJSONSerialization dataWithJSONObject:response options:0 error:NULL];
			fwrite(data.bytes, 1, data.length, stdout);
			fputc('\n', stdout);
			fflush(stdout);
		}
	}
	free(buffer);
	provider.mode = @"render-session";
	provider.modeReport = @{ @"steps": steps, @"metricsAfter": MADHarnessRenderMetrics(provider) };
	provider.exitStatus = 0;
	[provider writeReport];
	return 0;
}

int main(int argc, const char *argv[]) {
	@autoreleasepool {
#if defined(_WIN32)
		// Match the public CLI entry: data formats and JSON framing are
		// byte-identical across platforms; keep the CRT from rewriting LF.
		_setmode(_fileno(stdout), _O_BINARY);
		_setmode(_fileno(stdin), _O_BINARY);
#endif
		NSString *specPath = nil;
		NSString *reportPath = nil;
		BOOL provisionOnly = NO;
		BOOL projectionMode = NO;
		BOOL definitionMode = NO;
		BOOL relativizeMode = NO;
		BOOL rebindMode = NO;
		BOOL receiptV3InspectMode = NO;
		BOOL receiptV3RecoverMode = NO;
		BOOL stagingSessionMode = NO;
		BOOL renderMode = NO;
		BOOL renderSessionMode = NO;
		BOOL renderAuthorityMode = NO;
		NSMutableArray<NSString *> *cliArguments = [NSMutableArray array];
		BOOL afterTerminator = NO;
		for (int i = 1; i < argc; i++) {
			NSString *arg = [NSString stringWithUTF8String: argv[i]] ?: @"";
			if (afterTerminator) {
				[cliArguments addObject: arg];
				continue;
			}
			if ([arg isEqualToString: @"--"]) { afterTerminator = YES; continue; }
			if ([arg isEqualToString: @"--provision-only"]) { provisionOnly = YES; continue; }
			if ([arg isEqualToString: @"--projection"]) { projectionMode = YES; continue; }
			if ([arg isEqualToString: @"--definition"]) { definitionMode = YES; continue; }
			if ([arg isEqualToString: @"--relativize-document"]) { relativizeMode = YES; continue; }
			if ([arg isEqualToString: @"--rebind-query-database"]) { rebindMode = YES; continue; }
			if ([arg isEqualToString: @"--receipt-v3-inspect"]) { receiptV3InspectMode = YES; continue; }
			if ([arg isEqualToString: @"--receipt-v3-recover"]) { receiptV3RecoverMode = YES; continue; }
			if ([arg isEqualToString: @"--staging-session"]) { stagingSessionMode = YES; continue; }
			if ([arg isEqualToString: @"--render"]) { renderMode = YES; continue; }
			if ([arg isEqualToString: @"--render-session"]) { renderSessionMode = YES; continue; }
			if ([arg isEqualToString: @"--render-authority"]) { renderAuthorityMode = YES; continue; }
			if ([arg isEqualToString: @"--spec"] && i + 1 < argc) {
				specPath = [NSString stringWithUTF8String: argv[++i]] ?: nil;
				continue;
			}
			if ([arg isEqualToString: @"--report"] && i + 1 < argc) {
				reportPath = [NSString stringWithUTF8String: argv[++i]] ?: nil;
				continue;
			}
			[cliArguments addObject: arg];
		}
		if (specPath.length == 0) {
			fprintf(stderr, "Usage: mad-verified-delivery-harness --spec FILE [--report FILE] [--provision-only | --projection | --definition | --receipt-v3-inspect | --receipt-v3-recover | --staging-session | --render | --render-session | --render-authority | -- CLI-ARGS...]\n");
			return 2;
		}
		NSData *specData = [NSData dataWithContentsOfFile: specPath];
		id specObject = specData != nil
			? MADCLIStrictJSONObjectFromData(specData, NULL) : nil;
		if (![specObject isKindOfClass: [NSDictionary class]]) {
			fprintf(stderr, "harness: the fixture specification could not be read\n");
			return 2;
		}
		NSMutableDictionary *spec = [specObject mutableCopy];
		if (relativizeMode) {
			return MADHarnessRelativizeDocument([spec copy], reportPath);
		}
		if (rebindMode) {
			return MADHarnessRebindQueryDatabase([spec copy], reportPath);
		}
		if (receiptV3InspectMode) {
			return MADHarnessRunReceiptV3Inspect([spec copy], reportPath);
		}
		if (receiptV3RecoverMode) {
			return MADHarnessRunReceiptV3Recover([spec copy], reportPath);
		}
		NSMutableDictionary *provisionReport = [NSMutableDictionary dictionary];
		BOOL provisioned = MADHarnessProvisionFromSpec(spec, provisionReport);
		spec[@"__provisionReport"] = [provisionReport copy];

		MADHarnessProvider *provider = [[MADHarnessProvider alloc] init];
		provider.spec = [spec copy];
		provider.reportPath = reportPath;
		if (definitionMode) {
			provider.mode = @"definition";
			int status = MADHarnessRunDefinition(provider, [spec copy]);
			provider.exitStatus = status;
			[provider writeReport];
			return status;
		}
		if (provisionOnly) {
			provider.mode = @"provision";
			provider.exitStatus = provisioned ? 0 : 1;
			[provider writeReport];
			return provider.exitStatus;
		}
		if (!provisioned) {
			provider.mode = projectionMode ? @"projection" : @"cli";
			provider.exitStatus = 1;
			[provider writeReport];
			return 1;
		}
		[provider installInterlocksFromSpec];
		if (projectionMode) {
			provider.mode = @"projection";
			int status = MADHarnessRunProjection(provider, [spec copy]);
			provider.exitStatus = status;
			[provider clearInterlocks];
			[provider writeReport];
			return status;
		}
		if (renderMode) {
			int status = MADHarnessRunRenderMode([spec copy], provider, reportPath);
			[provider clearInterlocks];
			return status;
		}
		if (renderSessionMode) {
			int status = MADHarnessRunRenderSession([spec copy], provider, reportPath);
			[provider clearInterlocks];
			return status;
		}
		if (renderAuthorityMode) {
			int status = MADHarnessRunRenderAuthority([spec copy], provider, reportPath);
			[provider clearInterlocks];
			return status;
		}
		if (stagingSessionMode) {
			provider.mode = @"staging-session";
			provider.collectAttachedDocuments = NO;
			int status = MADHarnessRunStagingSession(provider, [spec copy]);
			provider.exitStatus = status;
			[provider clearInterlocks];
			[provider writeReport];
			return status;
		}
		provider.mode = ([cliArguments.firstObject isEqualToString: @"serve"]) ? @"serve" : @"cli";
		int status = MADCLIMainWithVerifiedDeliveryProvider([cliArguments copy], provider);
		provider.exitStatus = status;
		[provider clearInterlocks];
		[provider writeReport];
		return status;
	}
}
