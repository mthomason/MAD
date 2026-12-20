//
//  MADRenderAggregateDataSourceTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Stage 3E.3B.1 review: render-local aggregate reuse at the data source.
//  Every fixture is independent of the implementation under test; each
//  expectation is arithmetic over the fixture's own rows.
//

#include <TargetConditionals.h>
#import <XCTest/XCTest.h>
#import <dispatch/dispatch.h>

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADCacheProtocol.h>
#import <MADAPI/MADDatabaseResultsProtocol.h>

#import <MADSqlite3/MADDataTableFast.h>

#import "MADDocumentRenderDataSource.h"
#import "MADDocumentDataProtocol.h"
#import "MADReportFormatter.h"
#import "MADHeadlessDocument.h"
#import "MADQueryCacheAggregateFunction.h"
#import "MADQueryCacheAggregateFunctionParamaters.h"
#if TARGET_OS_IPHONE
#import "MADocument.h"
#endif

#pragma mark - Test doubles

@interface MADReviewCacheDelegate : NSObject <MADCacheProtocol, MADDatabaseResultsProtocol>
@property (nonatomic, strong) NSURL *cachedFilesDirectory;
@property (nonatomic, weak) MADDataTable *dataTable;
@end

@implementation MADReviewCacheDelegate
- (MADDataTable *)dataTableForQuery:(MADQuery *)query { return self.dataTable; }
@end

/// Test double for a report formatter with synthetic page membership.  The
/// production formatter validates records through validatedRowIDsForPage:error:;
/// this double answers that same validated entry point with the rows the test
/// supplies, without reading a layout store.
@interface MADReviewFormatter : MADReportFormatter
@property (nonatomic, assign) NSUInteger reviewGroupCount;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSArray<NSNumber *> *> *reviewPageRows;
@end

@implementation MADReviewFormatter
- (NSUInteger)numberOfGroups { return self.reviewGroupCount; }
- (NSUInteger)numberOfPages { return 0; }
- (NSArray<NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex {
	return self.reviewPageRows[@(pageIndex)] ?: @[];
}
- (NSArray<NSNumber *> *)validatedRowIDsForPage:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	if (error != NULL) *error = nil;
	return self.reviewPageRows[@(pageIndex)] ?: @[];
}
@end

#if TARGET_OS_IPHONE
@interface MADReviewRenderDocument : MADocument
#else
@interface MADReviewRenderDocument : MADHeadlessDocument
#endif
@property (nonatomic, strong) MADDataTableFast *reviewTable;
@property (nonatomic, strong) MADDataResult *reviewResult;
@property (nonatomic, strong) MADReportFormatter *reviewFormatter;
@property (nonatomic, assign) int64_t reviewQueryIdentifier;
@end

@implementation MADReviewRenderDocument
- (MADDataTableFast *)dataTable { return self.reviewTable; }
- (MADDataResult *)currentResult { return self.reviewResult; }
- (MADReportFormatter *)reportFormatter { return self.reviewFormatter; }
- (void)setReportFormatter:(MADReportFormatter *)reportFormatter { self.reviewFormatter = reportFormatter; }
- (int64_t)renderQueryIdentifier { return self.reviewQueryIdentifier; }
- (void)setRenderQueryIdentifier:(int64_t)queryIdentifier { self.reviewQueryIdentifier = queryIdentifier; }
- (NSString *)filename { return @"MADReview"; }
- (RptqStoreContext *)storeContext { return nil; }
- (RptqDocument *)activeDocumentModel { return nil; }
- (MADDatabase *)database { return nil; }
- (void)resetSectionLayoutManagers { }
- (void)prepareForQuery { }
- (void)format { }
- (BOOL)cacheExist { return NO; }
- (NSURL *)urlDataTableCache { return nil; }
@end

/// A data source whose page membership and page-edge rows are set by the test,
/// so repagination can be exercised deterministically without a live layout.
@interface MADReviewPageDataSource : MADDocumentRenderDataSource
@property (nonatomic, strong) NSDictionary<NSNumber *, NSArray<NSNumber *> *> *reviewPageRows;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSNumber *> *reviewFirstRows;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSNumber *> *reviewLastRows;
@end

@implementation MADReviewPageDataSource
- (void)setReviewPageRows:(NSDictionary<NSNumber *, NSArray<NSNumber *> *> *)reviewPageRows {
	_reviewPageRows = reviewPageRows;
	if ([self.reportFormatter isKindOfClass:[MADReviewFormatter class]]) {
		((MADReviewFormatter *)self.reportFormatter).reviewPageRows = reviewPageRows;
	}
}
- (NSArray<NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex {
	return self.reviewPageRows[@(pageIndex)] ?: @[];
}
- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	NSNumber *rowID = self.reviewFirstRows[@(pageIndex)];
	return rowID != nil ? [self.dataTable dataForRow:rowID.unsignedIntegerValue error:error] : nil;
}
- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	NSNumber *rowID = self.reviewLastRows[@(pageIndex)];
	return rowID != nil ? [self.dataTable dataForRow:rowID.unsignedIntegerValue error:error] : nil;
}
@end

/// A table whose first SELECT fails deterministically, to prove a failed
/// evaluation is never stored and a retry evaluates again.
@interface MADReviewFlakyTable : MADDataTableFast
@property (nonatomic, assign) BOOL failNextSelect;
@end

@implementation MADReviewFlakyTable
- (NSObject <NSCopying, NSSecureCoding> *)runSelectQuery:(MADQuery <MADQueryDataBindingProtocol> *)query
												   error:(NSError * __autoreleasing *)error {
	if (self.failNextSelect) {
		self.failNextSelect = NO;
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADReviewFlakyTable" code:7
									 userInfo:@{ NSLocalizedDescriptionKey: @"injected aggregate failure" }];
		}
		return nil;
	}
	return [super runSelectQuery:query error:error];
}
@end

/// A table whose first SELECT pauses on a semaphore so a concurrent cache
/// lookup/invalidation can be interleaved deterministically.  It answers a
/// fixed typed value to keep the test about the data source cache, not the
/// table's SQLite connection.
@interface MADReviewPausedTable : MADDataTableFast
@property (nonatomic, strong) dispatch_semaphore_t started;
@property (nonatomic, strong) dispatch_semaphore_t proceed;
@property (nonatomic, assign) NSInteger evaluationCount;
@property (nonatomic, assign) BOOL pauseNext;
@property (nonatomic, assign) long long answer;
@end

@implementation MADReviewPausedTable
- (NSObject <NSCopying, NSSecureCoding> *)runSelectQuery:(MADQuery <MADQueryDataBindingProtocol> *)query
												   error:(NSError * __autoreleasing *)error {
	self.evaluationCount += 1;
	if (self.pauseNext) {
		self.pauseNext = NO;
		dispatch_semaphore_signal(self.started);
		dispatch_semaphore_wait(self.proceed, DISPATCH_TIME_FOREVER);
	}
	return @(self.answer);
}
@end

/// Counts aggregate SELECT evaluations without touching SQLite, to observe
/// render-local cache reuse and displacement.
@interface MADReviewCountingTable : MADDataTableFast
@property (nonatomic, assign) NSInteger evaluationCount;
@end

@implementation MADReviewCountingTable
- (NSObject <NSCopying, NSSecureCoding> *)runSelectQuery:(MADQuery <MADQueryDataBindingProtocol> *)query
												   error:(NSError * __autoreleasing *)error {
	self.evaluationCount += 1;
	return @1;
}
@end

#pragma mark - Tests

@interface MADRenderAggregateDataSourceTests : XCTestCase
@property (nonatomic, strong) NSMutableArray<NSURL *> *directories;
@end

@implementation MADRenderAggregateDataSourceTests

- (void)setUp {
	[super setUp];
	self.directories = [NSMutableArray array];
}

- (void)tearDown {
	for (NSURL *directory in self.directories) {
		[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
	}
	self.directories = nil;
	[super tearDown];
}

#pragma mark Fixtures

- (MADDataColumn *)column:(NSString *)identifier type:(MADDataType)type {
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:identifier];
	column.fieldName = identifier;
	column.type = type;
	return column;
}

- (NSURL *)newCacheDirectory {
	NSURL *directory = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
		URLByAppendingPathComponent:[NSString stringWithFormat:@"MADReviewAgg-%@", NSUUID.UUID.UUIDString]
						 isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES attributes:nil error:NULL];
	[self.directories addObject:directory];
	return directory;
}

- (MADDataTableFast *)newTableWithColumns:(NSArray<MADDataColumn *> *)columns
									 rows:(NSArray<NSArray *> *)rows
								  tagBase:(NSUInteger)tagBase {
	[self newCacheDirectory];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:tagBase cacheDirectory:self.directories.lastObject];
	for (MADDataColumn *column in columns) {
		[table addColumn:column];
	}
	[table beginBulkInsert];
	for (NSArray *row in rows) {
		NSError *error = nil;
		BOOL ok = [table addRow:row error:&error];
		XCTAssertTrue(ok, @"addRow failed: %@", error);
	}
	[table endBulkInsert];
	return table;
}

- (MADDataResult *)resultForTable:(MADDataTableFast *)table identifier:(NSString *)identifier {
	NSURL *url = table.rowDatabaseURL ?: [NSURL fileURLWithPath:@"/tmp/review.maddb"];
	return [[MADDataResult alloc] initWithIdentifier:identifier
										   dataTable:table
									  rowDatabaseURL:url
										columnMapURL:[url URLByDeletingPathExtension]];
}

- (MADReviewRenderDocument *)documentWithResult:(MADDataResult *)result {
	MADReviewRenderDocument *document =
		[[MADReviewRenderDocument alloc] initWithFileURL:[NSURL fileURLWithPath:@"/tmp/MADReview.mad"]];
	MADReviewFormatter *formatter = [[MADReviewFormatter alloc] init];
	formatter.reviewGroupCount = 2;
	document.reviewFormatter = formatter;
	document.reviewResult = result;
	document.reviewTable = result.dataTable;
	return document;
}

- (long long)integerValueOf:(id)value {
	if ([value isKindOfClass:[NSNumber class]]) return [((NSNumber *)value) longLongValue];
	return 0;
}

#pragma mark - Group membership identity in the cache key

// Rows differ in membership depending on which field defines the group.  Both
// fields are String and both groups are labelled "A", so a key that omits the
// group column's identity cannot tell the two predicates apart.
- (void)testSectionSumTracksGroupFieldMembership {
	MADDataTableFast *table = [self newTableWithColumns:@[
		[self column:@"g1" type:MADDataTypeString],
		[self column:@"g2" type:MADDataTypeString],
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[
		@[@"A", @"B", @1],
		@[@"A", @"C", @10],
		@[@"D", @"A", @100],
		@[@"E", @"A", @1000],
	] tagBase:9001];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-1"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];

	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"g1" ascending:YES]]];
	NSError *error = nil;
	id first = [datasource dataForRows:nil column:@"amount" groups:@[@"A"]
							  function:MTAggregateFunctionTypeSum
							   groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:first], (long long)11, @"g1 = A sums rows 1-2");

	// Same generation, same table, same group label, different group column.
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"g2" ascending:YES]]];
	error = nil;
	id second = [datasource dataForRows:nil column:@"amount" groups:@[@"A"]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:second], (long long)1100, @"g2 = A sums rows 3-4");
}

// Reversing the group levels with the same raw key values selects a different
// row set: ("A","B") means (g1=A,g2=B) one way and (g2=A,g1=B) the other.
- (void)testSectionSumTracksReversedGroupOrder {
	MADDataTableFast *table = [self newTableWithColumns:@[
		[self column:@"g1" type:MADDataTypeString],
		[self column:@"g2" type:MADDataTypeString],
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[
		@[@"A", @"B", @10],
		@[@"B", @"A", @20],
	] tagBase:9002];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-2"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];

	[table sortUsingDescriptors:@[
		[NSSortDescriptor sortDescriptorWithKey:@"g1" ascending:YES],
		[NSSortDescriptor sortDescriptorWithKey:@"g2" ascending:YES],
	]];
	NSError *error = nil;
	id first = [datasource dataForRows:nil column:@"amount" groups:@[@"A", @"B"]
							  function:MTAggregateFunctionTypeSum
							   groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:first], (long long)10, @"(g1=A, g2=B) is row 1");

	[table sortUsingDescriptors:@[
		[NSSortDescriptor sortDescriptorWithKey:@"g2" ascending:YES],
		[NSSortDescriptor sortDescriptorWithKey:@"g1" ascending:YES],
	]];
	error = nil;
	id second = [datasource dataForRows:nil column:@"amount" groups:@[@"A", @"B"]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:second], (long long)20, @"(g2=A, g1=B) is row 2");
}

// Two distinct IEEE doubles whose NSNumber stringValue is the same "1" are
// different SQLite group keys.  The predicate binds the exact double; the key
// must distinguish them too.
- (void)testSectionSumDistinguishesCloselySpacedDoubleGroupKeys {
	MADDataTableFast *table = [self newTableWithColumns:@[
		[self column:@"grp" type:MADDataTypeDouble],
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[
		@[@(1.0000000000000002), @10],
		@[@(1.0000000000000004), @20],
	] tagBase:9003];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-3"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"grp" ascending:YES]]];

	NSDictionary *row1 = [table dataForRow:1 error:NULL];
	NSDictionary *row2 = [table dataForRow:2 error:NULL];
	XCTAssertNotNil(row1[@"grp"]);
	XCTAssertNotNil(row2[@"grp"]);
	XCTAssertFalse([row1[@"grp"] isEqual:row2[@"grp"]]);
	XCTAssertTrue([((NSNumber *)row1[@"grp"]).stringValue isEqualToString:((NSNumber *)row2[@"grp"]).stringValue],
				  @"fixture: NSNumber stringValue collapses these adjacent doubles");

	NSError *error = nil;
	id first = [datasource dataForRows:nil column:@"amount" groups:@[row1[@"grp"]]
							  function:MTAggregateFunctionTypeSum
							   groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:first], (long long)10);

	error = nil;
	id second = [datasource dataForRows:nil column:@"amount" groups:@[row2[@"grp"]]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:second], (long long)20);
}

#pragma mark - Page membership and pagination

- (void)testPageAggregatesTrackRepagination {
	MADDataTableFast *table = [self newTableWithColumns:@[
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[
		@[@10], @[@20], @[@30],
	] tagBase:9004];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-4"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADReviewPageDataSource *datasource =
		[[MADReviewPageDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];

	datasource.reviewPageRows = @{ @0: @[@1, @2] };
	datasource.reviewFirstRows = @{ @0: @1 };
	datasource.reviewLastRows = @{ @0: @2 };
	NSError *error = nil;
	id sum1 = [datasource dataForRows:@[@1, @2] column:@"amount" groups:@[]
							 function:MTAggregateFunctionTypeSum
							  groupBy:MTAggregateGroupByTypePage error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:sum1], (long long)30);
	id first1 = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeFirst scope:MTAggregateGroupByTypePage
		groupKeys:@[] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:first1], (long long)10);
	id last1 = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeLast scope:MTAggregateGroupByTypePage
		groupKeys:@[] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:last1], (long long)20);

	// Repaginate so page 0 holds different rows.
	datasource.reviewPageRows = @{ @0: @[@2, @3] };
	datasource.reviewFirstRows = @{ @0: @2 };
	datasource.reviewLastRows = @{ @0: @3 };
	error = nil;
	id sum2 = [datasource dataForRows:@[@2, @3] column:@"amount" groups:@[]
							 function:MTAggregateFunctionTypeSum
							  groupBy:MTAggregateGroupByTypePage error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:sum2], (long long)50);
	id first2 = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeFirst scope:MTAggregateGroupByTypePage
		groupKeys:@[] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:first2], (long long)20);
	id last2 = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeLast scope:MTAggregateGroupByTypePage
		groupKeys:@[] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:last2], (long long)30);

	// Same membership, reversed display order: SUM is order-independent, but
	// First/Last must follow the new order.
	datasource.reviewPageRows = @{ @0: @[@3, @2] };
	datasource.reviewFirstRows = @{ @0: @3 };
	datasource.reviewLastRows = @{ @0: @2 };
	error = nil;
	id first3 = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeFirst scope:MTAggregateGroupByTypePage
		groupKeys:@[] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:first3], (long long)30);
	id last3 = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeLast scope:MTAggregateGroupByTypePage
		groupKeys:@[] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:last3], (long long)20);
}

#pragma mark - Generation, failure and document boundaries

- (void)testRefreshReplacesCachedValuesAndExplicitPinKeepsItsGeneration {
	MADDataTableFast *oldTable = [self newTableWithColumns:@[
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[@[@1], @[@2]] tagBase:9005];
	MADDataResult *oldResult = [self resultForTable:oldTable identifier:@"review-gen-old"];
	MADReviewRenderDocument *document = [self documentWithResult:oldResult];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:oldResult explicitly:YES];

	NSError *error = nil;
	id oldSum = [datasource dataForRows:nil column:@"amount" groups:@[]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:oldSum], (long long)3);

	// A refresh publishes a new generation with identical shape and row ids
	// but different values; the explicit pin keeps reading the old result.
	MADDataTableFast *newTable = [self newTableWithColumns:@[
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[@[@10], @[@20]] tagBase:9006];
	MADDataResult *newResult = [self resultForTable:newTable identifier:@"review-gen-new"];
	document.reviewResult = newResult;
	document.reviewTable = newTable;
	error = nil;
	id pinnedSum = [datasource dataForRows:nil column:@"amount" groups:@[]
								  function:MTAggregateFunctionTypeSum
								   groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:pinnedSum], (long long)3,
				   @"an explicitly pinned export keeps its captured generation");

	// Formatting for the new generation re-pins and clears the reuse snapshot.
	[datasource pinResult:newResult explicitly:NO];
	error = nil;
	id newSum = [datasource dataForRows:nil column:@"amount" groups:@[]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:newSum], (long long)30);
}

- (void)testFailedEvaluationIsNotCachedAndRetryEvaluatesAgain {
	[self newCacheDirectory];
	MADReviewFlakyTable *flaky = [[MADReviewFlakyTable alloc] initWithId:9008 cacheDirectory:self.directories.lastObject];
	[flaky addColumn:[self column:@"amount" type:MADDataTypeInteger]];
	[flaky beginBulkInsert];
	NSError *ignored = nil;
	XCTAssertTrue([flaky addRow:@[@2] error:&ignored]);
	XCTAssertTrue([flaky addRow:@[@3] error:&ignored]);
	[flaky endBulkInsert];
	MADDataResult *result = [self resultForTable:flaky identifier:@"review-gen-flaky"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];
	flaky.failNextSelect = YES;

	NSError *error = nil;
	id failed = [datasource dataForRows:nil column:@"amount" groups:@[]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(failed);
	XCTAssertNotNil(error);

	error = nil;
	id retry = [datasource dataForRows:nil column:@"amount" groups:@[]
							  function:MTAggregateFunctionTypeSum
							   groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertNotNil(retry);
	XCTAssertEqual([self integerValueOf:retry], (long long)5);
}

- (void)testTwoDocumentsWithOverlappingNodeIdentifiersStayIndependent {
	MADDataTableFast *tableA = [self newTableWithColumns:@[
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[@[@5]] tagBase:9009];
	MADDataTableFast *tableB = [self newTableWithColumns:@[
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[@[@500]] tagBase:9010];
	MADDataResult *resultA = [self resultForTable:tableA identifier:@"review-shared"];
	MADDataResult *resultB = [self resultForTable:tableB identifier:@"review-shared"];
	MADReviewRenderDocument *documentA = [self documentWithResult:resultA];
	MADReviewRenderDocument *documentB = [self documentWithResult:resultB];
	documentA.reviewQueryIdentifier = 42;
	documentB.reviewQueryIdentifier = 42;
	MADDocumentRenderDataSource *sourceA =
		[[MADDocumentRenderDataSource alloc] initWithDocument:documentA];
	MADDocumentRenderDataSource *sourceB =
		[[MADDocumentRenderDataSource alloc] initWithDocument:documentB];
	[sourceA pinResult:resultA explicitly:NO];
	[sourceB pinResult:resultB explicitly:NO];

	NSError *error = nil;
	id sumA = [sourceA dataForRows:nil column:@"amount" groups:@[]
						  function:MTAggregateFunctionTypeSum
						   groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	id sumB = [sourceB dataForRows:nil column:@"amount" groups:@[]
						  function:MTAggregateFunctionTypeSum
						   groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:sumA], (long long)5);
	XCTAssertEqual([self integerValueOf:sumB], (long long)500);
}

- (void)testFirstLastPreservesNullAndEmptyGroupDistinctions {
	MADDataTableFast *table = [self newTableWithColumns:@[
		[self column:@"grp" type:MADDataTypeString],
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[
		@[@"A", [NSNull null]],
		@[@"B", @0],
	] tagBase:9011];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-null"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"grp" ascending:YES]]];

	NSError *error = nil;
	id nullFirst = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeFirst scope:MTAggregateGroupByTypeSection
		groupKeys:@[@"A"] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(nullFirst, [NSNull null]);
	id nullFirstAgain = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeFirst scope:MTAggregateGroupByTypeSection
		groupKeys:@[@"A"] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(nullFirstAgain, [NSNull null]);

	id zeroLast = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeLast scope:MTAggregateGroupByTypeSection
		groupKeys:@[@"B"] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(zeroLast, @0);

	id missingGroup = [datasource firstLastAggregateValueForField:@"amount"
		function:MTAggregateFunctionTypeFirst scope:MTAggregateGroupByTypeSection
		groupKeys:@[@"missing"] groupNumber:0 pageIndex:0 error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(missingGroup, @"");
}


#pragma mark - Aggregate definition types

- (void)testEnumArithmeticAggregateIsAccepted {
	MADQueryCacheAggregateFunction *query = nil;
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:@"main.tbl.status"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeEnum;
	NSDictionary *parameters = @{
		@(MADParametersQueryCacheAggregateTableName): @"main.tbl",
		@(MADParametersQueryCacheAggregateGroupByType): @(MTAggregateGroupByTypePage),
		@(MADParametersQueryCacheAggregateAggregateFunctionType): @(MTAggregateFunctionTypeSum),
		@(MADParametersQueryCacheAggregateFieldKey): @"main.tbl.status",
		@(MADParametersQueryCacheAggregatePredicates): @[],
		@(MADParametersQueryCacheAggregateFieldDescriptors): @{ @"main.tbl.status": column },
		@(MADParametersQueryCacheAggregateRowids): @[ @1 ],
	};
	query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];
	NSError *error = nil;
	NSString *sql = [query getSql:&error];
	XCTAssertNotNil(sql, @"an enum is stored as SQLite INTEGER; SUM must remain supported: %@", error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(sql, @"SELECT SUM(main.tbl.status) FROM main.tbl WHERE rowid = 1");
}


- (void)testSectionSumKeepsFoldedNullAndEmptyGroupKeysDistinct {
	MADDataTableFast *table = [self newTableWithColumns:@[
		[self column:@"grp" type:MADDataTypeString],
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[
		@[@"Alpha", @1],
		@[@"alpha", @10],
		@[[NSNull null], @100],
		@[@"", @1000],
	] tagBase:9012];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-keys"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"grp" ascending:YES]]];

	NSError *error = nil;
	id alpha = [datasource dataForRows:nil column:@"amount" groups:@[@"ALPHA"]
							  function:MTAggregateFunctionTypeSum
							   groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:alpha], (long long)11, @"LSASC fold groups Alpha/alpha");
	error = nil;
	id alphaAgain = [datasource dataForRows:nil column:@"amount" groups:@[@"AlPhA"]
								   function:MTAggregateFunctionTypeSum
									groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:alphaAgain], (long long)11);
	error = nil;
	id nullGroup = [datasource dataForRows:nil column:@"amount" groups:@[[NSNull null]]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:nullGroup], (long long)100);
	error = nil;
	id emptyGroup = [datasource dataForRows:nil column:@"amount" groups:@[@""]
								function:MTAggregateFunctionTypeSum
								 groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:emptyGroup], (long long)1000);
}

- (void)testSectionSumDistinguishesExactDecimalGroupKeys {
	MADDataTableFast *table = [self newTableWithColumns:@[
		[self column:@"grp" type:MADDataTypeDecimal],
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[
		@[@"1.0", @10],
		@[@"1.00", @20],
		@[@"1.5", @300],
		@[@"1.0000000000000000000000000000000000001", @1000],
		@[@"1.0000000000000000000000000000000000002", @2000],
	] tagBase:9013];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-deckeys"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"grp" ascending:YES]]];

	NSError *error = nil;
	id one = [datasource dataForRows:nil column:@"amount"
							  groups:@[[NSDecimalNumber decimalNumberWithString:@"1"]]
							function:MTAggregateFunctionTypeSum
							 groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:one], (long long)30, @"1.0 and 1.00 are one collated group");
	error = nil;
	id oneScaled = [datasource dataForRows:nil column:@"amount"
								   groups:@[[NSDecimalNumber decimalNumberWithString:@"1.000"]]
								 function:MTAggregateFunctionTypeSum
								  groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:oneScaled], (long long)30,
				   @"canonical decimal key reuses the equal-value group");

	error = nil;
	id near1 = [datasource dataForRows:nil column:@"amount"
							   groups:@[[NSDecimalNumber decimalNumberWithString:@"1.0000000000000000000000000000000000001"]]
							 function:MTAggregateFunctionTypeSum
							  groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:near1], (long long)1000);
	error = nil;
	id near2 = [datasource dataForRows:nil column:@"amount"
							   groups:@[[NSDecimalNumber decimalNumberWithString:@"1.0000000000000000000000000000000000002"]]
							 function:MTAggregateFunctionTypeSum
							  groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:near2], (long long)2000);
}

- (void)testStaleEvaluationAfterPinChangeDoesNotAffectNewGeneration {
	[self newCacheDirectory];
	MADReviewPausedTable *oldTable = [[MADReviewPausedTable alloc] initWithId:9014 cacheDirectory:self.directories.lastObject];
	oldTable.started = dispatch_semaphore_create(0);
	oldTable.proceed = dispatch_semaphore_create(0);
	oldTable.answer = 3;
	oldTable.pauseNext = YES;
	[oldTable addColumn:[self column:@"amount" type:MADDataTypeInteger]];
	MADDataResult *oldResult = [self resultForTable:oldTable identifier:@"review-gen-old"];
	MADDataTableFast *newTable = [self newTableWithColumns:@[
		[self column:@"amount" type:MADDataTypeInteger],
	] rows:@[@[@10], @[@20]] tagBase:9015];
	MADDataResult *newResult = [self resultForTable:newTable identifier:@"review-gen-new"];
	MADReviewRenderDocument *document = [self documentWithResult:oldResult];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:oldResult explicitly:NO];

	__block long long oldAnswer = 0;
	dispatch_group_t group = dispatch_group_create();
	dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		NSError *error = nil;
		id value = [datasource dataForRows:nil column:@"amount" groups:@[]
								  function:MTAggregateFunctionTypeSum
								   groupBy:MTAggregateGroupByTypeReport error:&error];
		oldAnswer = [self integerValueOf:value];
	});
	XCTAssertEqual(dispatch_semaphore_wait(oldTable.started, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), 0L);

	// Invalidate/replace the snapshot while the old evaluation is paused after
	// its cache miss.  The new generation's lookup must not wait on the old work.
	[datasource pinResult:newResult explicitly:NO];
	NSError *error = nil;
	id newAnswer = [datasource dataForRows:nil column:@"amount" groups:@[]
								   function:MTAggregateFunctionTypeSum
									groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:newAnswer], (long long)30);

	dispatch_semaphore_signal(oldTable.proceed);
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	XCTAssertEqual(oldAnswer, (long long)3);

	error = nil;
	id newAgain = [datasource dataForRows:nil column:@"amount" groups:@[]
								  function:MTAggregateFunctionTypeSum
								   groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:newAgain], (long long)30,
				   @"a stale evaluation inserted under the old key cannot answer the new generation");
}

- (void)testConcurrentSameKeyMissComputesTwiceButAnswersAgree {
	[self newCacheDirectory];
	MADReviewPausedTable *table = [[MADReviewPausedTable alloc] initWithId:9016 cacheDirectory:self.directories.lastObject];
	table.started = dispatch_semaphore_create(0);
	table.proceed = dispatch_semaphore_create(0);
	table.answer = 9;
	table.pauseNext = YES;
	[table addColumn:[self column:@"amount" type:MADDataTypeInteger]];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-double"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];

	__block long long first = 0, second = 0;
	dispatch_group_t group = dispatch_group_create();
	dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		NSError *error = nil;
		id value = [datasource dataForRows:nil column:@"amount" groups:@[]
								  function:MTAggregateFunctionTypeSum
								   groupBy:MTAggregateGroupByTypeReport error:&error];
		first = [self integerValueOf:value];
	});
	XCTAssertEqual(dispatch_semaphore_wait(table.started, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), 0L);
	NSError *error = nil;
	id secondValue = [datasource dataForRows:nil column:@"amount" groups:@[]
									function:MTAggregateFunctionTypeSum
									 groupBy:MTAggregateGroupByTypeReport error:&error];
	second = [self integerValueOf:secondValue];
	XCTAssertNil(error);
	dispatch_semaphore_signal(table.proceed);
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	XCTAssertEqual(first, (long long)9);
	XCTAssertEqual(second, (long long)9);
	XCTAssertEqual(table.evaluationCount, (NSInteger)2,
				   @"a lock around the dictionary does not make misses single-flight; duplicate work is observable");

	error = nil;
	id third = [datasource dataForRows:nil column:@"amount" groups:@[]
							  function:MTAggregateFunctionTypeSum
							   groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual([self integerValueOf:third], (long long)9);
	XCTAssertEqual(table.evaluationCount, (NSInteger)2, @"the stored typed result is reused afterwards");
}


- (void)testReportScopeEntrySurvivesPageAndGroupCachePressure {
	[self newCacheDirectory];
	MADReviewCountingTable *table = [[MADReviewCountingTable alloc] initWithId:9017 cacheDirectory:self.directories.lastObject];
	[table addColumn:[self column:@"grp" type:MADDataTypeString]];
	[table addColumn:[self column:@"amount" type:MADDataTypeInteger]];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"grp" ascending:YES]]];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-pressure"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];

	NSError *error = nil;
	id report = [datasource dataForRows:nil column:@"amount" groups:@[]
							   function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertNotNil(report);
	XCTAssertEqual(table.evaluationCount, (NSInteger)1);

	for (NSUInteger index = 1; index <= 300; index++) {
		error = nil;
		id section = [datasource dataForRows:nil column:@"amount"
									 groups:@[[NSString stringWithFormat:@"g%03lu", (unsigned long)index]]
								   function:MTAggregateFunctionTypeSum
									groupBy:MTAggregateGroupByTypeSection error:&error];
		XCTAssertNil(error);
		XCTAssertNotNil(section);
	}
	XCTAssertEqual(table.evaluationCount, (NSInteger)301);

	error = nil;
	id reportAgain = [datasource dataForRows:nil column:@"amount" groups:@[]
									function:MTAggregateFunctionTypeSum
									 groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertNotNil(reportAgain);
	XCTAssertEqual(table.evaluationCount, (NSInteger)301,
				   @"the expensive report-scope result is not displaced by 300 group entries");

	error = nil;
	[datasource dataForRows:nil column:@"amount" groups:@[@"g001"]
				   function:MTAggregateFunctionTypeSum
					groupBy:MTAggregateGroupByTypeSection error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(table.evaluationCount, (NSInteger)302,
				   @"the bounded capacity still evicts old non-report entries");
}

- (void)testCacheCapacityStillBoundsReportScopedEntries {
	[self newCacheDirectory];
	MADReviewCountingTable *table = [[MADReviewCountingTable alloc] initWithId:9018 cacheDirectory:self.directories.lastObject];
	NSMutableArray<NSString *> *columns = [NSMutableArray array];
	for (NSUInteger index = 0; index < 40; index++) {
		NSString *name = [NSString stringWithFormat:@"c%02lu", (unsigned long)index];
		[table addColumn:[self column:name type:MADDataTypeInteger]];
		[columns addObject:name];
	}
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-reportbound"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];
	MTAggregateFunctionType functions[] = {
		MTAggregateFunctionTypeSum, MTAggregateFunctionTypeMean,
		MTAggregateFunctionTypeCount, MTAggregateFunctionTypeMin,
		MTAggregateFunctionTypeMax, MTAggregateFunctionTypeFirst,
		MTAggregateFunctionTypeLast,
	};
	NSError *error = nil;
	[datasource dataForRows:nil column:columns.firstObject groups:@[]
				   function:functions[0] groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	NSInteger afterFirst = table.evaluationCount;
	for (NSString *column in columns) {
		for (size_t f = 0; f < sizeof(functions) / sizeof(functions[0]); f++) {
			if ([column isEqualToString:columns.firstObject] && f == 0) continue;
			error = nil;
			[datasource dataForRows:nil column:column groups:@[]
						   function:functions[f] groupBy:MTAggregateGroupByTypeReport error:&error];
			XCTAssertNil(error);
		}
	}
	NSInteger beforeRepeat = table.evaluationCount;
	error = nil;
	[datasource dataForRows:nil column:columns.firstObject groups:@[]
				   function:functions[0] groupBy:MTAggregateGroupByTypeReport error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(table.evaluationCount, beforeRepeat + 1,
				   @"more than 256 report-scope results still evict the oldest");
	XCTAssertGreaterThan(beforeRepeat, afterFirst);
}

- (void)testCacheCapacityBoundariesAndCyclic257Keys {
	[self newCacheDirectory];
	MADReviewCountingTable *table = [[MADReviewCountingTable alloc] initWithId:9019 cacheDirectory:self.directories.lastObject];
	[table addColumn:[self column:@"grp" type:MADDataTypeString]];
	[table addColumn:[self column:@"amount" type:MADDataTypeInteger]];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"grp" ascending:YES]]];
	MADDataResult *result = [self resultForTable:table identifier:@"review-gen-boundary"];
	MADReviewRenderDocument *document = [self documentWithResult:result];
	MADDocumentRenderDataSource *datasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:document];
	[datasource pinResult:result explicitly:NO];
	__block NSError *error = nil;
	void (^sumGroup)(NSString *) = ^(NSString *key) {
		error = nil;
		id value = [datasource dataForRows:nil column:@"amount" groups:@[key]
								  function:MTAggregateFunctionTypeSum
								   groupBy:MTAggregateGroupByTypeSection error:&error];
		XCTAssertNil(error);
		XCTAssertNotNil(value);
	};
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	for (NSUInteger index = 0; index <= 256; index++) {
		[keys addObject:[NSString stringWithFormat:@"g%03lu", (unsigned long)index]];
	}

	// 255 entries fit and all 255 repeat as hits.
	for (NSUInteger index = 0; index < 255; index++) sumGroup(keys[index]);
	XCTAssertEqual(table.evaluationCount, (NSInteger)255);
	for (NSUInteger index = 0; index < 255; index++) sumGroup(keys[index]);
	XCTAssertEqual(table.evaluationCount, (NSInteger)255);

	// The 256th entry fits and still leaves every entry resident.
	sumGroup(keys[255]);
	XCTAssertEqual(table.evaluationCount, (NSInteger)256);
	for (NSUInteger index = 0; index < 256; index++) sumGroup(keys[index]);
	XCTAssertEqual(table.evaluationCount, (NSInteger)256);

	// The 257th entry evicts exactly the oldest entry (g000).
	sumGroup(keys[256]);
	XCTAssertEqual(table.evaluationCount, (NSInteger)257);
	for (NSUInteger index = 1; index <= 256; index++) sumGroup(keys[index]);
	XCTAssertEqual(table.evaluationCount, (NSInteger)257);
	sumGroup(keys[0]);
	XCTAssertEqual(table.evaluationCount, (NSInteger)258,
				   @"the 257th entry displaces the least-recently used group result");

	// A cyclic 257-key working set exceeds capacity, so after the initial fill
	// each full cycle misses every key once and never grows beyond 256 entries.
	[self newCacheDirectory];
	MADReviewCountingTable *cyclicTable = [[MADReviewCountingTable alloc] initWithId:9020 cacheDirectory:self.directories.lastObject];
	[cyclicTable addColumn:[self column:@"grp" type:MADDataTypeString]];
	[cyclicTable addColumn:[self column:@"amount" type:MADDataTypeInteger]];
	[cyclicTable sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"grp" ascending:YES]]];
	MADDataResult *cyclicResult = [self resultForTable:cyclicTable identifier:@"review-gen-cyclic"];
	MADReviewRenderDocument *cyclicDocument = [self documentWithResult:cyclicResult];
	MADDocumentRenderDataSource *cyclicDatasource =
		[[MADDocumentRenderDataSource alloc] initWithDocument:cyclicDocument];
	[cyclicDatasource pinResult:cyclicResult explicitly:NO];
	void (^sumCyclic)(NSString *) = ^(NSString *key) {
		error = nil;
		id value = [cyclicDatasource dataForRows:nil column:@"amount" groups:@[key]
										function:MTAggregateFunctionTypeSum
										 groupBy:MTAggregateGroupByTypeSection error:&error];
		XCTAssertNil(error);
		XCTAssertNotNil(value);
	};
	for (NSUInteger index = 0; index <= 256; index++) sumCyclic(keys[index]);
	XCTAssertEqual(cyclicTable.evaluationCount, (NSInteger)257);
	for (NSUInteger cycle = 0; cycle < 2; cycle++) {
		for (NSUInteger index = 0; index <= 256; index++) sumCyclic(keys[index]);
		XCTAssertEqual(cyclicTable.evaluationCount, (NSInteger)(257 + (cycle + 1) * 257),
					   @"a cyclic 257-key workload exceeds the 256-entry bound and misses each key once per cycle");
	}
}

@end
