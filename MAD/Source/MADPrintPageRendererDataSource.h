//
//  MADPrintPageRendererDataSource.h
//  MAD
//
//  Created by Michael on 1/16/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MADPrintPageRendererDataSourceProtocol_h
#define MAD_MADPrintPageRendererDataSourceProtocol_h

#import <MADAPI/MADAliases.h>
#import <MAD/MADAggregateFunctionGroupByType.h>
#import <MAD/MADAggregateFunctionType.h>

#import <Foundation/NSObject.h>

@class MADDatabase, MADDataTableFast, MADReportFormatter, RptqDocumentElement, MADDocumentObjectDataReference;

/// Errors raised while resolving or calculating report elements during a page walk.
extern NSString * const MADReportRenderErrorDomain;

typedef NS_ENUM(NSInteger, MADReportRenderErrorCode) {
	/// The element's aggregate definition could not be resolved to a field key,
	/// function, group keys, or data source.
	MADReportRenderErrorAggregateDefinitionInvalid = 1,
	/// An aggregate query, group-key lookup or group-row read could not be generated,
	/// prepared, bound, or stepped.
	MADReportRenderErrorAggregateQueryFailed = 2,
	/// An aggregate result, group-key value or row value could not be represented as
	/// a finite result (non-finite decimal/float, invalid decimal text, or a failed
	/// value conversion).
	MADReportRenderErrorAggregateValueUnrepresentable = 3,
	/// A report page could not be built or drawn (missing drawing context, page
	/// layout failure, or a row that could not be added).
	MADReportRenderErrorPageBuildFailed = 4,
	/// A render override could not create its private operation scratch
	/// directory; the shared cache directory is never used as a fallback.
	MADReportRenderErrorScratchUnavailable = 5,
	/// The page-index or page-layout cache database could not be opened or
	/// initialized.  No pages are reported; the shared cache is untouched.
	MADReportRenderErrorCacheInitializationFailed = 6,
	/// A derived layout record or store failed validation and could not be
	/// rebuilt from the pinned verified rows; no partial page is presented.
	MADReportRenderErrorDerivedLayoutCorrupt = 7,
};

/// The affected element's store identifier (NSNumber), when one is available.
extern NSString * const MADReportRenderElementIdentifierErrorKey;
/// The affected page index (NSNumber).
extern NSString * const MADReportRenderPageIndexErrorKey;
/// The aggregate function display name, such as SUM or AVG (NSString).  A group-row
/// read that is not tied to one function reports @"aggregate".
extern NSString * const MADReportRenderAggregateFunctionErrorKey;
/// The aggregate field key the element references (NSString).
extern NSString * const MADReportRenderAggregateFieldErrorKey;
/// The operation that failed: @"aggregate", @"data", @"image" or @"barcode" (NSString).
extern NSString * const MADReportRenderOperationErrorKey;
/// The result-column key the element is bound to, when one applies (NSString).
extern NSString * const MADReportRenderFieldKeyErrorKey;

@protocol MADPrintPageRendererDataSourceProtocol <NSObject>

@property (readonly, nonatomic, strong) MADDatabase *database;
@property (readonly, nonatomic, strong) MADDataTableFast *dataTable;
@property (readwrite, nonatomic, strong) MADReportFormatter *reportFormatter;

- (NSArray <MADResult *> *)groupLevelKeys:(int64_t)rowID;
- (NSArray <MADResult *> *)groupKeys:(int64_t)rowID groupNumber:(int64_t)groupNumber;
- (NSArray <NSString *> *)groupLevelKeyNames;

- (NSDictionary <NSString *, MADResult *> *)dataForRow:(NSUInteger)rowID
												 error:(NSError * __autoreleasing *)error;
- (NSDictionary *)dataForRowReportFirst;
- (NSDictionary *)dataForRowReportLast;
- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex;
- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex;
- (NSDictionary *)dataForRow:(NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error;
- (NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys
											 groupID:(int64_t)groupID;
- (__kindof NSObject <NSCopying> *)dataForRows:(NSArray *)rowIDs
										column:(NSString *)columnKey
										groups:(NSArray *)groupKeys
									  function:(MTAggregateFunctionType)function
									   groupBy:(MTAggregateGroupByType)groupBy;
- (NSUInteger)rowIDFirstOfReport;
- (NSUInteger)rowIDLastOfReport;
- (NSUInteger)rowIDFirstOfPage:(NSUInteger)page;
- (NSUInteger)rowIDLastOfPage:(NSUInteger)page;
- (NSArray <NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex;

/// The read transaction a page draw wraps its cell reads in, on the data source's
/// pinned table (MADDocumentRenderDataSource -dataTable).  The page builder calls
/// these rather than `dataTable beginReadTransaction` so the transaction and the
/// cell reads share one generation.
- (void)beginReadTransaction;
- (void)commitReadTransaction;

- (void)updatePrintingReportFormatter;

@optional

/// YES while the formatter is producing a clearly labelled design preview of a
/// prior result whose row semantics still match the working definition.  A
/// missing result field renders as an explicit placeholder in this mode; final
/// rendering, verification and export never set it.
- (BOOL)isDesignPreviewMode;

/// Error-reporting forms of the aggregate and row reads.  A data source that
/// implements these reports SQL and conversion failures through @c error; the
/// page walk prefers them and falls back to the required selectors only for test
/// doubles or older conformers.
- (nullable __kindof NSObject <NSCopying> *)dataForRows:(NSArray *)rowIDs
												  column:(NSString *)columnKey
												  groups:(NSArray *)groupKeys
												function:(MTAggregateFunctionType)function
												 groupBy:(MTAggregateGroupByType)groupBy
												   error:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys
													  groupID:(int64_t)groupID
														error:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSArray <MADResult *> *)groupKeys:(int64_t)rowID
								  groupNumber:(int64_t)groupNumber
										error:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSDictionary *)dataForRowReportFirst:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSDictionary *)dataForRowReportLast:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex
										 error:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex
										error:(NSError * _Nullable __autoreleasing *)error;

/// Typed First/Last value for one field and scope.  `groupKeys` are the already
/// resolved ancestor keys for section scope; `pageIndex` addresses the page for
/// page scope.  A data source that implements this may reuse one typed result across
/// placements within an unchanged prepared render; other data sources are still
/// driven through the required selectors above.
- (nullable __kindof NSObject <NSCopying, NSSecureCoding> *)firstLastAggregateValueForField:(NSString *)columnKey
	function:(MTAggregateFunctionType)function
	scope:(MTAggregateGroupByType)scope
	groupKeys:(nullable NSArray *)groupKeys
	groupNumber:(int64_t)groupNumber
	pageIndex:(NSUInteger)pageIndex
	error:(NSError * _Nullable __autoreleasing *)error;

@end

#endif
