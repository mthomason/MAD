//
//  MADDataTypeTests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the MADDataType enum: the name mapping and the sort-selector
//  lookup that every database driver shares.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/NSData+Comparison.h>
#import <Foundation/NSDecimalNumber.h>
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
#import <MADFoundation/MADAggregateDiagnostics.h>
#import <dispatch/dispatch.h>
#endif

@interface MADDataTypeTests : XCTestCase
@end

@implementation MADDataTypeTests

- (void)testEnumRawValues {
	// The enum skips value 4; the values below are the source of truth for
	// persistence and the SQL result-binding path.
	XCTAssertEqual(MADDataTypeBit, 0);
	XCTAssertEqual(MADDataTypeBlob, 1);
	XCTAssertEqual(MADDataTypeDate, 2);
	XCTAssertEqual(MADDataTypeDateTime, 3);
	XCTAssertEqual(MADDataTypeFloat, 5);
	XCTAssertEqual(MADDataTypeGeometry, 6);
	XCTAssertEqual(MADDataTypeImage, 7);
	XCTAssertEqual(MADDataTypeInteger, 8);
	XCTAssertEqual(MADDataTypeNumber, 9);
	XCTAssertEqual(MADDataTypeSet, 10);
	XCTAssertEqual(MADDataTypeString, 11);
	XCTAssertEqual(MADDataTypeTime, 12);
	XCTAssertEqual(MADDataTypeTimeStamp, 13);
	XCTAssertEqual(MADDataTypeYear, 14);
	XCTAssertEqual(MADDataTypeUnknown, 15);
	XCTAssertEqual(MADDataTypeDecimal, 16);
	XCTAssertEqual(MADDataTypeDouble, 17);
	XCTAssertEqual(MADDataTypeEnum, 18);
	XCTAssertEqual(MADDataTypeInt24, 19);
	XCTAssertEqual(MADDataTypeLong, 20);
	XCTAssertEqual(MADDataTypeLongLong, 21);
	XCTAssertEqual(MADDataTypeVarChar, 22);
	XCTAssertEqual(MADDataTypeShort, 23);
	XCTAssertEqual(MADDataTypeNull, 24);
}

- (void)testNameMapping {
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeBit), @"MADDataTypeBit");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeBlob), @"MADDataTypeBlob");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeString), @"MADDataTypeString");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeUnknown), @"MADDataTypeUnknown");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeDecimal), @"MADDataTypeDecimal");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeNull), @"MADDataTypeNull");
	// The skipped value (4) falls through to the default.
	XCTAssertEqualObjects(NSStringFromMADDataType((MADDataType)4), @"Unknown");
}

- (void)testSortSelectorForString {
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeString), @selector(mad_orderedCompare:));
}

- (void)testSortSelectorForBlob {
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeBlob), @selector(compareData:));
}

- (void)testSortSelectorForNumericAndOthers {
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeInteger), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeFloat), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeDate), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeDouble), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeNull), @selector(compare:));
}

- (void)testDecimalCanonicalAndExactRange {
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"1158.38"), @"1158.38");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"  +001158.3800 "), @"1158.38");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"-0.00"), @"0");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"0"), @"0");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"1.25e2"), @"125");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"1e-3"), @"0.001");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"12345678901234567890123456789012345678"),
						  @"12345678901234567890123456789012345678");
	XCTAssertNil(MADDecimalCanonicalString(@"123456789012345678901234567890123456789"));
	XCTAssertNil(MADDecimalCanonicalString(@"0.123456789012345678901234567890123456789"));
	XCTAssertNil(MADDecimalCanonicalString(@"not-a-number"));
	XCTAssertNil(MADDecimalCanonicalString(@"1e999999"));
	XCTAssertTrue(MADDecimalStringIsNonFinite(@"NaN"));
	XCTAssertTrue(MADDecimalStringIsNonFinite(@"-Infinity"));
	XCTAssertFalse(MADDecimalStringIsNonFinite(@"1.0"));
	unichar nul = 0;
	NSString *embeddedNUL = [[@"1" stringByAppendingString: [NSString stringWithCharacters: &nul length: 1]] stringByAppendingString: @"tail"];
	XCTAssertNil(MADDecimalCanonicalString(embeddedNUL), @"text after an embedded NUL is not silently dropped");
	XCTAssertFalse(MADDecimalStringIsNonFinite(embeddedNUL));
	NSString *nanNUL = [[@"nan" stringByAppendingString: [NSString stringWithCharacters: &nul length: 1]] stringByAppendingString: @"x"];
	XCTAssertFalse(MADDecimalStringIsNonFinite(nanNUL), @"non-finite spelling must consume the whole string");

	NSDecimalNumber *parsed = MADDecimalNumberFromString(@"1158.380");
	XCTAssertEqualObjects(parsed.stringValue, @"1158.38");
	XCTAssertNil(MADDecimalNumberFromString(@"NaN"));
}

- (void)testDecimalRoundingAndExactComparison {
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1158.3799999999999", 2), @"1158.38");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"2.345", 2), @"2.35");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-2.345", 2), @"-2.35");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-0.004", 2), @"0.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-0.00", 2), @"0.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1E-3", 2), @"0.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1234.5", 2), @"1234.50");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1e10", 2), @"10000000000.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"not-a-number", 2), @"not-a-number");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.05e2", 0), @"5");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.05e2", 2), @"5.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-0.05e2", 0), @"-5");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.0049e3", 2), @"4.90");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0", 4), @"0.0000");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0", 0), @"0");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1234", 0), @"1234");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-1234", 0), @"-1234");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"9.999", 2), @"10.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"99999999999999999999.99995", 4), @"100000000000000000000.0000");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-99999999999999999999.99995", 4), @"-100000000000000000000.0000");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.00009", 4), @"0.0001");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.00004", 4), @"0.0000");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1", 38), @"1.00000000000000000000000000000000000000");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1.5e-40", 38), @"0.00000000000000000000000000000000000000");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1.5e40", 4), @"15000000000000000000000000000000000000000.0000");
	unichar nul = 0;
	NSString *embeddedNUL = [[@"1" stringByAppendingString: [NSString stringWithCharacters: &nul length: 1]] stringByAppendingString: @"tail"];
	XCTAssertEqualObjects(MADDecimalStringAtScale(embeddedNUL, 2), embeddedNUL, @"embedded NUL is not a decimal");
	XCTAssertEqual(MADDecimalStringCompare(embeddedNUL, @"1"), NSOrderedDescending,
				   @"comparison includes bytes after an embedded NUL");

	XCTAssertEqual(MADDecimalStringCompare(@"-10", @"-2.5"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(MADDecimalCanonicalString(@"2.50"), MADDecimalCanonicalString(@"2.5")), NSOrderedSame);
	XCTAssertEqual(MADDecimalStringCompare(@"1.10", @"1.2"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"9007199254740993", @"9007199254740992"), NSOrderedDescending);
	// Canonical numbers order numerically and precede non-canonical text, keeping
	// the comparison transitive for mixed legacy values.
	XCTAssertEqual(MADDecimalStringCompare(@"9", @"10"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"10", @"1a"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"9", @"1a"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"1a", @"2a"), NSOrderedAscending);
}


#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS

/// Two simultaneous independent workloads on separate threads each own a
/// context.  Resetting one mid-flight neither clears nor contaminates the
/// other, and both finish with their own exact counts.
- (void)testDiagnosticContextsIsolateConcurrentWorkloads {
	__block MADAggregateDiagnosticContext contextA;
	__block MADAggregateDiagnosticContext contextB;
	MADAggregateDiagnosticContextReset(&contextA);
	MADAggregateDiagnosticContextReset(&contextB);
	dispatch_queue_t queue = dispatch_queue_create("mad.diag.workloads", DISPATCH_QUEUE_CONCURRENT);
	dispatch_group_t group = dispatch_group_create();
	dispatch_semaphore_t readyA = dispatch_semaphore_create(0);
	dispatch_semaphore_t readyB = dispatch_semaphore_create(0);
	dispatch_semaphore_t goA = dispatch_semaphore_create(0);
	dispatch_semaphore_t goB = dispatch_semaphore_create(0);

	dispatch_group_async(group, queue, ^{
		MADAggregateDiagnosticSave save;
		MADAggregateDiagnosticContextEnter(&contextA, &save);
		MAD_AGGREGATE_DIAG_ADD(MADDiag_cache_lookups, 1);
		dispatch_semaphore_signal(readyA);
		dispatch_semaphore_wait(goA, DISPATCH_TIME_FOREVER);
		for (int i = 0; i < 10; i++) MAD_AGGREGATE_DIAG_ADD(MADDiag_cache_lookups, 1);
		MAD_AGGREGATE_DIAG_ADD(MADDiag_decimal_sum_steps, 4);
		MADAggregateDiagnosticContextLeave(&save);
	});
	dispatch_group_async(group, queue, ^{
		MADAggregateDiagnosticSave save;
		MADAggregateDiagnosticContextEnter(&contextB, &save);
		MAD_AGGREGATE_DIAG_ADD(MADDiag_cache_lookups, 2);
		dispatch_semaphore_signal(readyB);
		dispatch_semaphore_wait(goB, DISPATCH_TIME_FOREVER);
		for (int i = 0; i < 20; i++) MAD_AGGREGATE_DIAG_ADD(MADDiag_cache_lookups, 1);
		MADAggregateDiagnosticContextLeave(&save);
	});

	XCTAssertEqual(dispatch_semaphore_wait(readyA, DISPATCH_TIME_FOREVER), 0L);
	XCTAssertEqual(dispatch_semaphore_wait(readyB, DISPATCH_TIME_FOREVER), 0L);
	// Both workers are paused inside their own contexts.  Resetting A must not
	// touch B's already-accumulated count.
	MADAggregateDiagnosticContextReset(&contextA);
	dispatch_semaphore_signal(goA);
	dispatch_semaphore_signal(goB);
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);

	XCTAssertEqual(contextA.counters.values[MADDiag_cache_lookups], (uint64_t)10);
	XCTAssertEqual(contextA.counters.values[MADDiag_decimal_sum_steps], (uint64_t)4);
	XCTAssertEqual(contextA.counters.values[MADDiag_cache_hits], (uint64_t)0);
	XCTAssertEqual(contextB.counters.values[MADDiag_cache_lookups], (uint64_t)22);
	XCTAssertEqual(contextB.counters.values[MADDiag_decimal_sum_steps], (uint64_t)0);
	XCTAssertEqual(contextB.counters.values[MADDiag_cache_hits], (uint64_t)0);
}

/// Thread-default contexts are worker-local too: resetting one thread's
/// default leaves another concurrent worker's counts intact.
- (void)testDiagnosticThreadDefaultsAreWorkerLocal {
	dispatch_queue_t queue = dispatch_queue_create("mad.diag.threads", DISPATCH_QUEUE_CONCURRENT);
	dispatch_group_t group = dispatch_group_create();
	dispatch_semaphore_t readyA = dispatch_semaphore_create(0);
	dispatch_semaphore_t readyB = dispatch_semaphore_create(0);
	dispatch_semaphore_t goA = dispatch_semaphore_create(0);
	dispatch_semaphore_t goB = dispatch_semaphore_create(0);
	__block uint64_t countA = 0;
	__block uint64_t countB = 0;
	dispatch_group_async(group, queue, ^{
		MADAggregateDiagnosticsReset();
		MAD_AGGREGATE_DIAG_ADD(MADDiag_page_builds, 5);
		dispatch_semaphore_signal(readyA);
		dispatch_semaphore_wait(goA, DISPATCH_TIME_FOREVER);
		MAD_AGGREGATE_DIAG_ADD(MADDiag_page_builds, 1);
		countA = MADAggregateDiagnosticCurrentContext()->counters.values[MADDiag_page_builds];
	});
	dispatch_group_async(group, queue, ^{
		MADAggregateDiagnosticsReset();
		MAD_AGGREGATE_DIAG_ADD(MADDiag_page_builds, 7);
		dispatch_semaphore_signal(readyB);
		dispatch_semaphore_wait(goB, DISPATCH_TIME_FOREVER);
		countB = MADAggregateDiagnosticCurrentContext()->counters.values[MADDiag_page_builds];
	});
	XCTAssertEqual(dispatch_semaphore_wait(readyA, DISPATCH_TIME_FOREVER), 0L);
	XCTAssertEqual(dispatch_semaphore_wait(readyB, DISPATCH_TIME_FOREVER), 0L);
	MADAggregateDiagnosticsReset();
	dispatch_semaphore_signal(goA);
	dispatch_semaphore_signal(goB);
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	XCTAssertEqual(countA, (uint64_t)6);
	XCTAssertEqual(countB, (uint64_t)7);
	XCTAssertEqual(MADAggregateDiagnosticCurrentContext()->counters.values[MADDiag_page_builds], (uint64_t)0);
}

/// Nesting restores the outer context; a queue hop adopts a context on the
/// worker and returns to the caller's context afterwards; combining happens
/// after the work has joined.
- (void)testDiagnosticNestingQueueHopAndCombine {
	__block MADAggregateDiagnosticContext outer;
	MADAggregateDiagnosticContext inner;
	MADAggregateDiagnosticContext worker;
	MADAggregateDiagnosticContextReset(&outer);
	MADAggregateDiagnosticContextReset(&inner);
	MADAggregateDiagnosticContextReset(&worker);

	MADAggregateDiagnosticSave outerSave;
	MADAggregateDiagnosticContextEnter(&outer, &outerSave);
	MAD_AGGREGATE_DIAG_ADD(MADDiag_layout_passes, 2);
	MADAggregateDiagnosticSave innerSave;
	MADAggregateDiagnosticContextEnter(&inner, &innerSave);
	MAD_AGGREGATE_DIAG_ADD(MADDiag_layout_passes, 5);
	MADAggregateDiagnosticContextLeave(&innerSave);
	MAD_AGGREGATE_DIAG_ADD(MADDiag_layout_passes, 1);

	dispatch_sync(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		MADAggregateDiagnosticSave hopSave;
		MADAggregateDiagnosticContextEnter(&outer, &hopSave);
		MAD_AGGREGATE_DIAG_ADD(MADDiag_page_builds, 3);
		MADAggregateDiagnosticContextLeave(&hopSave);
	});
	MADAggregateDiagnosticContextLeave(&outerSave);

	XCTAssertEqual(outer.counters.values[MADDiag_layout_passes], (uint64_t)3);
	XCTAssertEqual(outer.counters.values[MADDiag_page_builds], (uint64_t)3);
	XCTAssertEqual(inner.counters.values[MADDiag_layout_passes], (uint64_t)5);

	MAD_AGGREGATE_DIAG_ADD(MADDiag_page_builds, 9); // current thread default, not outer
	MADAggregateDiagnosticSave workerSave;
	MADAggregateDiagnosticContextEnter(&worker, &workerSave);
	MAD_AGGREGATE_DIAG_ADD(MADDiag_page_builds, 4);
	MADAggregateDiagnosticContextLeave(&workerSave);
	MADAggregateDiagnosticsMergeCounters(&outer, &worker.counters);
	MADAggregateDiagnosticContextMerge(&outer, &inner);
	MAD_AGGREGATE_DIAG_ADD(MADDiag_page_builds, 2);
	XCTAssertEqual(outer.counters.values[MADDiag_page_builds], (uint64_t)7);
	XCTAssertEqual(outer.counters.values[MADDiag_layout_passes], (uint64_t)8);
	XCTAssertEqual(MADAggregateDiagnosticCurrentContext()->counters.values[MADDiag_page_builds], (uint64_t)11);

	char summary[1024];
	size_t written = MADAggregateDiagnosticsFormatSummaryForContext(&outer, summary, sizeof(summary), "combine");
	XCTAssertGreaterThan(written, (size_t)0);
	XCTAssertEqual(strstr(summary, "tag=combine") != NULL, true);
	XCTAssertEqual(strstr(summary, "layout_passes=8") != NULL, true);
	XCTAssertEqual(strstr(summary, "page_builds=7") != NULL, true);
}

#endif

@end
