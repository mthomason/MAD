//
//  MADStatusLabelRefreshTests.m
//  MADDesignerUnitTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The per-page "Formatting page N." status message, driven end to end without a
//  database.  The app's path is:
//
//    MADReportFormatter -formatDocumentForcePageBreakWithFooterHeight:      (MAD)
//      -> MADNotificationDidFormatPage -reportFormatter:formattedPage:      (MAD, post)
//      -> MADRefreshOperationReload -reportFormatterDidFormatPage:          (app, observe)
//      -> -updateFormattingPage:                                            (app, hop to main)
//      -> MADViewerController -operation:didFormatPage:                     (app, protocol)
//      -> MADLabelStatus -updateRecordsReadStatusWithNumberOfPagesFormatted:
//      -> -updateStatusWithFormattingPage:                                  (inline on main; hop from background)
//      -> -updateDisplay
//
//  with -operationDidBeginFormatting: announcing the phase before the first post, and at
//  the end of the run -operation:updatePages: -> -updatePageStatus: writes the same label
//  line with the final page position.  The operation coalesces the posts -- newest page,
//  floored at 10 Hz, flushed once before the page position -- so the label is told a
//  bounded number of times.
//
//  MADLabelStatus and MADRefreshOperationReload are compiled into the app target, and the
//  test bundle's header search path does not include MADDesigner/Source, so their
//  interfaces are declared below and the symbols resolve against the running app -- the
//  same arrangement MADAppLogicTests.m uses for its app classes.
//
//  The label records every string it is ever asked to display, by overriding
//  -setAttributedText:.  That is what tells "never set" apart from "set, then immediately
//  replaced", which is the distinction a screenshot cannot make: -updateDisplay rebuilds
//  one mutable attributed string and assigns it whole, so each state lands in the history
//  even when it is on screen for less than a frame.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADOperation.h>
#import <MADFoundation/MADProgressTracker.h>
#import <MADAPI/MADNotificationDidReadRows.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADocumentResult.h>
#import <MAD/MADReportFormatter.h>
#import <MAD/MADPageOptions.h>
#import <MAD/MADReportSectionRepresentation.h>
#import <MAD/MADReportTextRepresentation.h>
#import <MAD/MADVisiblePageAggregateScheduler.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADSectionRepresentation.h>
#import <MAD/RptqDocumentSection.h>
#import <MADFoundation/MADKeyChain.h>
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
#import <MADFoundation/MADAggregateDiagnostics.h>
#endif
#import <MADSqlite3/MADDataTableFast.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <time.h>
#import <malloc/malloc.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADGroupOperation.h>
#import <MAD/MADocument.h>
#import <MAD/MADNotificationDidFormatPage.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADPrintPageRenderer.h>
#import <MAD/MADImageThumbnail.h>
#import <MAD/MADReportExporterJSONReport.h>
#import <MAD/MADReportExporterHTML.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementAggregate+Extras.h>
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqQueryField.h>
#import <MAD/MADAggregateFunctionType.h>
#import <MAD/MADAggregateFunctionInputType.h>
#import <MAD/MADAggregateFunctionGroupByType.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>

#import <UIKit/UIAlertController.h>
#import <UIKit/UIGraphics.h>
#import <UIKit/UIImage.h>
#import <UIKit/UIGraphicsImageRenderer.h>
#import <UIKit/UIPageViewController.h>
#import <UIKit/UIWindow.h>
#import <UIKit/UIWindowScene.h>
#import <QuartzCore/CADisplayLink.h>
#import <objc/runtime.h>

#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
static NSString *MADAggregateDiagTake(NSString *tag) {
	char buffer[16384];
	MADAggregateDiagnosticContext *context = MADAggregateDiagnosticCurrentContext();
	size_t written = MADAggregateDiagnosticsFormatSummaryForContext(context, buffer, sizeof(buffer), tag.UTF8String);
	MADAggregateDiagnosticContextReset(context);
	return [[NSString alloc] initWithBytes:buffer length:written encoding:NSUTF8StringEncoding] ?: @"";
}
#endif

@class MADReportLineRepresentation;
@interface MADReportPageRepresentation : NSObject
- (NSArray<__kindof MADReportSectionRepresentation *> *)allSections;
@end
@interface MADReportSectionRowsRepresentation : NSObject
- (NSArray<MADReportLineRepresentation *> *)allLines;
@end
@interface MADReportLineRepresentation : NSObject
@property (nonatomic, readonly) MADPrintPageElementType elementType;
- (nullable NSString *)text;
@end

static NSArray<NSDictionary *> *MADUxB1PageSections(MADReportPageRepresentation *page) {
	NSMutableArray<NSDictionary *> *sections = [NSMutableArray array];
	if (page == nil) return sections;
	for (MADReportSectionRepresentation *section in [page allSections]) {
		NSMutableArray<NSDictionary *> *lines = [NSMutableArray array];
		for (MADReportSectionRowsRepresentation *row in [section allRows]) {
			for (MADReportLineRepresentation *line in [row allLines]) {
				NSString *text = line.text;
				if (text != nil) {
					[lines addObject:@{ @"text": text, @"kind": @((long long)line.elementType) }];
				}
			}
		}
		[sections addObject:@{
			@"type": @((NSInteger)section.type),
			@"groupLevel": @(section.groupLevel),
			@"lines": lines,
		}];
	}
	return sections;
}

static NSArray<NSString *> *MADUxB1TextsForSectionKind(NSArray<NSDictionary *> *sections,
													   MADDocumentSectionType type,
													   NSInteger groupLevelOrMinusOne) {
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (NSDictionary *section in sections) {
		if ([section[@"type"] integerValue] != (NSInteger)type) continue;
		if (groupLevelOrMinusOne >= 0 &&
			[section[@"groupLevel"] integerValue] != groupLevelOrMinusOne) continue;
		for (NSDictionary *line in section[@"lines"]) {
			NSString *text = line[@"text"];
			if (text != nil) [texts addObject:text];
		}
	}
	return texts;
}

static NSArray<NSString *> *MADUxB1BodyIdTexts(NSArray<NSDictionary *> *sections) {
	NSMutableArray<NSString *> *ids = [NSMutableArray array];
	for (NSDictionary *section in sections) {
		if ([section[@"type"] integerValue] != (NSInteger)MADDocumentSectionTypeBody) continue;
		NSArray<NSDictionary *> *lines = section[@"lines"];
		if (lines.count > 0 && [lines[0][@"text"] isKindOfClass:[NSString class]]) {
			[ids addObject:lines[0][@"text"]];
		}
	}
	return ids;
}

static NSDictionary *MADUxB1FooterSummary(NSArray<NSDictionary *> *sections) {
	NSMutableDictionary *summary = [NSMutableDictionary dictionary];
	for (NSDictionary *section in sections) {
		NSInteger type = [section[@"type"] integerValue];
		NSString *key = type == (NSInteger)MADDocumentSectionTypeGroupFooter ? @"GroupFooter" :
			type == (NSInteger)MADDocumentSectionTypeReportFooter ? @"ReportFooter" : nil;
		if (key == nil) continue;
		NSMutableArray *lines = [NSMutableArray array];
		for (NSDictionary *line in section[@"lines"]) {
			[lines addObject:@{ @"text": line[@"text"] ?: @"", @"kind": line[@"kind"] }];
		}
		NSMutableArray *existing = summary[key] ?: [NSMutableArray array];
		[existing addObjectsFromArray:lines];
		summary[key] = existing;
	}
	return summary;
}

#pragma mark - App interfaces (reached through the host)

@interface MADLabelStatus : UILabel
- (void)updateRecordsReadStatusWithNumberOfPagesFormatted:(NSNumber *)numberOfRecs;
- (void)updateRecordsReadStatusWithNumberOfRecordsRead:(NSNumber *)numberOfRecs;
- (void)updatePageStatus:(MADReportPosition)reportPosition;
- (void)updateStatusWithTime:(NSString *)timeMessage;
- (void)updateRefreshStarted;
- (void)updateFormattingStarted;
- (void)displayErrorStatus:(NSString *)message detail:(nullable NSString *)detail;
- (void)clearErrorStatus;
@property (nonatomic, readonly, getter=isDisplayingErrorStatus) BOOL displayingErrorStatus;
@end

@class MADOperationRefreshReload, MADRefreshOperationReload;

@interface MADViewerController : UIPageViewController
@property (nonatomic, weak) MADLabelStatus *labelStatus;
@property (nonatomic, readonly, nullable) MADVisiblePageAggregateScheduler *visiblePageAggregateScheduler;
@property (nonatomic, strong) id pageSlider;
@property (nonatomic, strong) id printPageRendererReport;
- (instancetype)initWithCoder:(NSCoder *)aDecoder;
+ (instancetype)newViewerController:(MADocument *)document;
- (void)setDocument:(MADocument *)document;
- (void)operationDidFinish:(MADOperation *)operation errors:(NSArray<NSError *> *)errors;
- (void)operation:(MADOperation *)operation updateRecordsRead:(NSUInteger)records;
- (void)operation:(MADOperation *)operation updatePages:(NSUInteger)numberOfPages;
- (void)operation:(MADOperation *)operation didFormatPage:(NSNotification *)sender;
- (void)operation:(MADOperation *)operation setDisplayActive:(BOOL)active;
- (void)operation:(MADOperation *)operation finishReload:(MADocument *)document;
- (void)operationDidBeginFormatting:(MADOperation *)operation;
- (void)documentPageController:(id)pageController
			didFailToRenderPage:(NSUInteger)pageNumber
						  error:(NSError *)error;
+ (BOOL)isRefreshCancellationError:(nullable NSError *)error;
+ (NSString *)errorDetailForError:(nullable NSError *)error fallback:(nullable NSString *)fallback;
+ (NSString *)formattedRefreshDate:(nullable NSDate *)date locale:(nullable NSLocale *)locale;
+ (NSString *)refreshFailureStatusForPreviousResult:(BOOL)hasPreviousResult
								previousRefreshDate:(nullable NSDate *)previousRefreshDate
											locale:(nullable NSLocale *)locale;
+ (NSString *)refreshCancellationStatusForPreviousResult:(BOOL)hasPreviousResult
									 previousRefreshDate:(nullable NSDate *)previousRefreshDate
												 locale:(nullable NSLocale *)locale;
+ (NSString *)renderFailureStatusMessage;
+ (NSString *)refreshRequiredMessageForLoadState:(NSInteger)state;
+ (NSString *)staleQueryPreviewMessage;
+ (NSString *)staleQueryRequiresRefreshMessage;
- (void)activity:(id)sender;
- (void)viewDidAppear:(BOOL)animated;
- (void)refresh:(id)sender;
- (MADPrintPageRenderer *)printPageRenderer;
- (void)reportPrintFailureWithError:(nullable NSError *)error renderer:(nullable MADPrintPageRenderer *)renderer;
- (void)setDocument:(MADocument *)document;
@property (nonatomic, weak) MADOperationRefreshReload *activeRefreshOperation;
@property (nonatomic, weak) MADRefreshOperationReload *activeReloadOperation;
@property (nonatomic, weak) MADOperationRefreshReload *lastFinishedRefreshOperation;
@property (nonatomic, weak) MADRefreshOperationReload *lastFinishedReloadOperation;
- (BOOL)isCurrentOperation:(nullable MADOperation *)operation;
+ (NSUInteger)pageNumberFromText:(nullable NSString *)text;
- (BOOL)goToPageNumberText:(nullable NSString *)text;
- (BOOL)moveToPageAtIndex:(NSUInteger)index;
- (void)cancelActiveRefresh;
- (void)setDisplayInactive;
- (void)setDisplayActive;
- (nullable id)visiblePageViewController;
- (void)pageViewController:(UIPageViewController *)pageViewController didFinishAnimating:(BOOL)finished previousViewControllers:(nullable NSArray *)previousViewControllers transitionCompleted:(BOOL)completed;
- (void)viewDidDisappear:(BOOL)animated;
- (void)willMoveToParentViewController:(nullable UIViewController *)parent;
- (void)didMoveToParentViewController:(nullable UIViewController *)parent;
@end

@protocol MADPageSliderProtocol <NSObject>
- (void)sliderDidChangeToPage:(NSUInteger)page;
@end

@interface MADSliderPageVertical : UIControl
@property (nonatomic) float minimumValue;
@property (nonatomic) float maximumValue;
@property (nonatomic) float value;
@property (nonatomic, getter=isContinuous) BOOL continuous;
@property (nonatomic, readonly, getter=isTrackingTouch) BOOL trackingTouch;
- (CGRect)trackRect;
- (CGRect)thumbRect;
- (float)valueForPointInBounds:(CGPoint)point;
- (void)setValue:(float)value animated:(BOOL)animated;
- (void)cancelTrackingInteraction;
@end

@interface MADPageSlider : UIView
@property (nonatomic) NSUInteger numberOfPages;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (nonatomic, weak) id <MADPageSliderProtocol> sliderDelegate;
@property (readonly, strong, getter=pageSlider) MADSliderPageVertical *slider;
@property (readonly, nonatomic) NSUInteger currentPageIndex;
@property (readonly, nonatomic, getter=isScrubbing) BOOL scrubbing;
@property (readonly, nonatomic, getter=isPageIndicatorVisible) BOOL pageIndicatorVisible;
@property (nonatomic) float value;
@property (readonly, nonatomic) float minimumValue;
@property (readonly, nonatomic) float maximumValue;
- (void)setCurrentPageIndex:(NSUInteger)pageIndex animated:(BOOL)animated;
- (void)hidePageIndicatorAnimated:(BOOL)animated;
+ (NSUInteger)pageIndexForSliderValue:(float)value numberOfPages:(NSUInteger)numberOfPages;
+ (float)sliderValueForPageIndex:(NSUInteger)pageIndex numberOfPages:(NSUInteger)numberOfPages;
+ (NSString *)indicatorTextForPageIndex:(NSUInteger)pageIndex
						  numberOfPages:(NSUInteger)numberOfPages
								 locale:(nullable NSLocale *)locale;
- (void)accessibilityIncrement;
- (void)accessibilityDecrement;
@end

@interface MADScrubberRecorder : NSObject <MADPageSliderProtocol>
@property (nonatomic, strong) NSMutableArray<NSNumber *> *pages;
@end

@implementation MADScrubberRecorder

- (NSMutableArray<NSNumber *> *)pages {
	if (_pages == nil) _pages = [NSMutableArray array];
	return _pages;
}

- (void)sliderDidChangeToPage:(NSUInteger)page {
	[self.pages addObject:@(page)];
}

@end

@interface MADReportPageView : UIView
@property (nonatomic, weak) id delegatePage;
@property (nonatomic, assign) BOOL drawBlankPage;
@property (nonatomic, strong, readonly, nullable) NSError *renderError;
@property (nonatomic, assign, readonly) BOOL hasPendingAggregate;
@end

@interface MADPageViewAttributes : NSObject
- (instancetype)initWithCurrentPage:(NSUInteger)currentPageNumber
							  total:(NSUInteger)numberOfPages
							   size:(CGSize)size;
@end

@interface MADDocumentPageController : UIViewController
@property (nonatomic, weak) id delegate;
@property (readonly, nonatomic, weak) UIView *documentView;
@property (readonly, nonatomic, weak) UIScrollView *documentScroller;
- (MADPrintPageRenderer *)printPageRenderer;
- (nullable NSString *)accessibilityPageContent;
- (NSUInteger)pageNumber;
+ (instancetype)newDocumentPageController:(MADocument *)document
						   pageAttributes:(MADPageViewAttributes *)pageAttributes;
- (instancetype)initWithDocument:(MADocument *)document
			  andPageAttributtes:(MADPageViewAttributes *)pageAttributes;
@end

@interface MADTestFailingRenderer : MADPrintPageRenderer
@property (nonatomic, strong) NSError *failure;
@property (nonatomic, assign) NSUInteger drawCalls;
@end

@interface MTDocumentObjectNewAggregateViewController : UITableViewController
@property (nonatomic, weak) id aggregateDelegate;
@property (nonatomic, weak) MADocument *document;
@property (nonatomic, assign) MTAggregateFunctionType aggregateFunctionType;
@property (nonatomic, assign) MTAggregateGroupByType aggregateGroupByType;
@property (nonatomic, assign) MTAggregateFunctionInputType aggregateInputType;
@property (nonatomic, assign) int32_t groupTypeSectionNumber;
@property (nonatomic, assign) int64_t fieldObjectID;
@property (nonatomic, assign) int64_t formulaObjectID;
@property (nonatomic, assign) BOOL editmode;
- (void)setAggregateObjectToEdit:(RptqDocumentElementAggregate *)aggregateDocumentObject;
- (void)viewWillAppear:(BOOL)animated;
- (void)didSelectFunction:(MTAggregateFunctionType)aggregateFunctionType;
- (void)tableViewControllerChooseFieldDidFinish:(id)controller withFieldID:(int64_t)fieldID;
@end

@interface MADTestAggregateDelegateSpy : NSObject
@property (nonatomic, assign) NSUInteger calls;
@property (nonatomic, assign) MTAggregateFunctionInputType lastInputType;
@property (nonatomic, assign) int64_t lastInputObject;
@property (nonatomic, assign) MTAggregateFunctionType lastFunctionType;
@end

@implementation MADTestAggregateDelegateSpy
- (void)didUpdateggregateFunctionWithType:(MTAggregateFunctionType)functionType
								inputType:(MTAggregateFunctionInputType)inputType
							  inputObject:(int64_t)objectID
								groupType:(MTAggregateGroupByType)groupType
							  groupNumber:(int32_t)groupNumber {
	(void)groupType;
	(void)groupNumber;
	self.calls += 1;
	self.lastFunctionType = functionType;
	self.lastInputType = inputType;
	self.lastInputObject = objectID;
}
@end

@implementation MADTestFailingRenderer
- (BOOL)drawPageAtIndex:(NSInteger) __unused index
				 inRect:(CGRect) __unused pageRect
				  error:(NSError * _Nullable __autoreleasing *)error {
	self.drawCalls += 1;
	if (error != NULL) *error = self.failure;
	return NO;
}
@end

@interface MADTestFailingBuildRenderer : MADPrintPageRenderer
@property (nonatomic, strong) NSError *failure;
@end

@implementation MADTestFailingBuildRenderer
- (MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger) __unused pageIndex
										  context:(CGContextRef) __unused ctx
									   inPageRect:(CGRect) __unused pageRect
											 error:(NSError * _Nullable __autoreleasing *)error {
	if (error != NULL) *error = self.failure;
	return nil;
}
@end

@interface MADTestPageDelegate : NSObject
@property (nonatomic, assign) NSUInteger pageNumber;
@property (nonatomic, strong) MADPrintPageRenderer *renderer;
@property (nonatomic, strong) NSDate *lastCacheDate;
@property (nonatomic, strong) NSURL *thumbnailURL;
@property (nonatomic, strong) NSURL *documentURL;
@property (nonatomic, assign) NSUInteger failureCount;
@property (nonatomic, assign) NSUInteger failedPageNumber;
@property (nonatomic, strong) NSError *failedError;
@end

@implementation MADTestPageDelegate
- (MADPrintPageRenderer *)printPageRenderer { return self.renderer; }
- (void)reportPageView:(id __unused)pageView didFailToRenderPage:(NSUInteger)pageNumber error:(NSError *)error {
	self.failureCount += 1;
	self.failedPageNumber = pageNumber;
	self.failedError = error;
}
@end

@interface MADTestPrintingDelegate : NSObject
@property (nonatomic, strong) MADPrintPageRenderer *renderer;
@property (nonatomic, assign) NSUInteger failureCount;
@property (nonatomic, assign) NSUInteger failedPageNumber;
@property (nonatomic, strong) NSError *failedError;
@end

@implementation MADTestPrintingDelegate
- (MADPrintPageRenderer *)printPageRenderer { return self.renderer; }
- (void)documentPageController:(id __unused)pageController
			didFailToRenderPage:(NSUInteger)pageNumber
						  error:(NSError *)error {
	self.failureCount += 1;
	self.failedPageNumber = pageNumber;
	self.failedError = error;
}
@end

@interface MADTestHostController : UIViewController
@end
@implementation MADTestHostController
- (BOOL)shouldAutomaticallyForwardAppearanceMethods { return NO; }
@end

@interface MADRefreshOperationReload : NSOperation
- (instancetype)initWithDocument:(MADocument *)document
				  viewController:(id)viewController;
@property (nonatomic, weak) NSOperation *groupOperation;
@end

// MADViewerController's half of MADOperationRefreshReloadProtocol.  The protocol header is
// app source too, so the message set is repeated here; the reload operation only ever
// sends these six selectors.
@protocol MADRefreshReloadObserverProtocol <NSObject>
- (void)operation:(MADOperation *)operation updatePages:(NSUInteger)numberOfPages;
- (void)operation:(MADOperation *)operation updateRecordsRead:(NSUInteger)records;
- (void)operation:(MADOperation *)operation setDisplayActive:(BOOL)active;
- (void)operation:(MADOperation *)operation finishReload:(MADocument *)document;
- (void)operation:(MADOperation *)operation didReadRows:(NSNotification *)sender;
- (void)operation:(MADOperation *)operation didFormatPage:(NSNotification *)sender;
- (void)operationDidBeginFormatting:(MADOperation *)operation;
@end

#pragma mark - Recording label

@interface MADRecordingLabelStatus : MADLabelStatus
@property (nonatomic, strong) NSMutableArray<NSString *> *displayHistory;
@end

@implementation MADRecordingLabelStatus

- (NSMutableArray<NSString *> *)displayHistory {
	if (_displayHistory == nil) {
		_displayHistory = [[NSMutableArray alloc] init];
	}
	return _displayHistory;
}

- (void)setAttributedText:(NSAttributedString *)attributedText {
	// -updateDisplay hands the label the same NSMutableAttributedString every time and
	// mutates it in place, so the string has to be copied here -- recording the
	// reference makes every entry show the *last* state instead of the one assigned.
	NSString *text = [attributedText.string copy];
	if (text != nil) {
		[self.displayHistory addObject:text];
	}
	[super setAttributedText:attributedText];
}

@end

#pragma mark - Test doubles

// The reload operation's document, cut down to the six things it reads: -prepareForQuery,
// -reportFormatter, -format / -formatContentChange, -numberOfPages, -numberOfResults and
// the -refreshed flag.  Its format stands in for MADReportFormatter's, posting the same
// MADNotificationDidFormatPagesName the formatter posts at each page break; the
// formatter's own posting is pinned by the MAD framework suite, so what is under test here
// is the app-side hand-off from that post to the label.
@interface MADTestReloadDocument : MADocument
@property (nonatomic, assign) NSUInteger testNumberOfPages;
@property (nonatomic, assign) NSUInteger testNumberOfResults;
@property (nonatomic, assign) NSUInteger formatCallCount;
// The pause between page breaks, so a test can give the format a wall-clock window
// the way a large report has one.  0 formats as fast as the loop runs.
@property (nonatomic, assign) NSTimeInterval testPostInterval;
@end

@implementation MADTestReloadDocument

- (void)prepareForQuery { }

- (void)format {
	self.formatCallCount = self.formatCallCount + 1;
	[self testPostFormatPages];
}

- (void)formatContentChange {
	self.formatCallCount = self.formatCallCount + 1;
	[self testPostFormatPages];
}

- (void)testPostFormatPages {
	// The real singleton, so the per-post throttle behaves as it does in the app.
	for (NSUInteger page = 1; page <= self.testNumberOfPages; page++) {
		[[MADNotificationDidFormatPage sharedObject] reportFormatter:nil formattedPage:page];
		if (self.testPostInterval > 0.0) {
			[NSThread sleepForTimeInterval:self.testPostInterval];
		}
	}
}

- (NSUInteger)numberOfPages { return self.testNumberOfPages; }
- (NSUInteger)numberOfResults { return self.testNumberOfResults; }

@end

// Refresh chain double: no store/database, so the ordinary refresh pipeline can be
// driven with swizzled child executes to exercise completion semantics.
@interface MADTestRefreshReloadDocument : MADTestReloadDocument
@end

@implementation MADTestRefreshReloadDocument

- (MADDatabase *)database { return nil; }
- (RptqStoreContext *)storeContext { return nil; }

@end

// The viewer's side of the protocol, which is the only object the reload operation talks
// to.  The two calls that matter are copied from MADViewerController:
// -operation:didFormatPage: hands each posted page number to the label, and
// -operation:updatePages: hands it the final page position, which is what replaces the
// formatting line when the format finishes.
@interface MADRecordingStatusViewController : NSObject <MADRefreshReloadObserverProtocol>
@property (nonatomic, strong) MADRecordingLabelStatus *label;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *formattedPages;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *recordedRecords;
@property (nonatomic, assign) BOOL finishedReload;
@property (nonatomic, assign) BOOL sawFormattingBegin;
@end

@implementation MADRecordingStatusViewController

- (NSMutableArray<NSNumber *> *)formattedPages {
	if (_formattedPages == nil) {
		_formattedPages = [[NSMutableArray alloc] init];
	}
	return _formattedPages;
}

- (NSMutableArray<NSNumber *> *)recordedRecords {
	if (_recordedRecords == nil) {
		_recordedRecords = [[NSMutableArray alloc] init];
	}
	return _recordedRecords;
}

- (void)operation:(MADOperation * __unused)operation didFormatPage:(NSNotification *)sender {
	NSNumber *pageNumber = sender.userInfo[MTDatabaseNumberOfPagesFormattedKey];
	[self.formattedPages addObject:(pageNumber ?: @0)];
	[self.label updateRecordsReadStatusWithNumberOfPagesFormatted:pageNumber];
}

- (void)operationDidBeginFormatting:(MADOperation * __unused)operation {
	self.sawFormattingBegin = YES;
	[self.label updateFormattingStarted];
}

- (void)operation:(MADOperation * __unused)operation updatePages:(NSUInteger)numberOfPages {
	[self.label updatePageStatus:MADReportPositionMake(0, numberOfPages)];
}

- (void)operation:(MADOperation * __unused)operation updateRecordsRead:(NSUInteger)records {
	[self.recordedRecords addObject:@(records)];
	[self.label updateRecordsReadStatusWithNumberOfRecordsRead:@(records)];
}

- (void)operation:(MADOperation * __unused)operation finishReload:(MADocument * __unused)document {
	self.finishedReload = YES;
}

- (void)operation:(MADOperation * __unused)operation setDisplayActive:(BOOL __unused)active { }

- (void)operation:(MADOperation * __unused)operation didReadRows:(NSNotification * __unused)sender { }

@end

#pragma mark - Main-thread heartbeat

// Counts how often the main run loop gets to fire a 10 ms repeating timer.  Drawing
// happens on the main run loop, so a format that floods the main queue with label
// work shows up here as a run with almost no beats -- the UI is not drawing no matter
// what the label's attributed text says.  Ten a second is the rate the run loop is
// expected to service; the test floors the count rather than pinning it.
@interface MADMainThreadHeartbeat : NSObject
@property (nonatomic, assign) NSUInteger beats;
- (void)start;
- (void)stop;
@end

@implementation MADMainThreadHeartbeat {
	NSTimer *_timer;
}

- (void)start {
	[_timer invalidate];
	_timer = [NSTimer scheduledTimerWithTimeInterval:0.01
											 target:self
										   selector:@selector(beat:)
										   userInfo:nil
											repeats:YES];
}

- (void)stop {
	[_timer invalidate];
	_timer = nil;
}

- (void)beat:(NSTimer * __unused)timer {
	self.beats = self.beats + 1;
}

@end

#pragma mark - Tests

#pragma mark - Row progress operation interfaces (reached through the host)

@interface MADOperationRefreshReload : MADGroupOperation
- (instancetype)initWithDocument:(MADocument *)document
				  viewController:(id)viewController
			  databaseConnection:(id)databaseConnection;
@property (readonly) BOOL completedSuccessfully;
@property (readonly) NSUInteger rowsReceivedCount;
@property (readonly) NSUInteger rowDeliveriesScheduled;
@property (readonly) NSUInteger rowDeliveriesCompleted;
@property (readonly) NSUInteger lastDeliveredRowCount;
- (void)reportDocumentDidReadRows:(NSNotification *)sender;
- (void)finishRowProgressWithValue:(NSUInteger)value success:(BOOL)success;
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
- (MADAggregateDiagnosticCounters)diagnosticCounters;
#endif
@end

@interface MADProgressProgressDocument : MADocument
@property (nonatomic, strong) id progressDatabase;
@end

@implementation MADProgressProgressDocument

- (MADDatabase *)database {
	return (MADDatabase *)self.progressDatabase;
}

@end

// Deterministic scheduler/clock for MADProgressTracker: time only moves when a
// test moves it, and scheduled UI work only runs when a test runs it.  This is
// the stalled main thread without sleeping or wall-clock flakiness.
@interface MADProgressTestScheduler : NSObject
@property (nonatomic, assign) NSTimeInterval now;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *dueTimes;
@property (nonatomic, strong) NSMutableArray<dispatch_block_t> *blocks;
- (MADProgressScheduler)scheduler;
- (MADProgressClock)clock;
- (void)runDueBlocks;
@property (nonatomic, readonly) NSUInteger pendingCount;
@end

@implementation MADProgressTestScheduler

- (instancetype)init {
	if (self = [super init]) {
		_now = 100.0;
		_dueTimes = [NSMutableArray array];
		_blocks = [NSMutableArray array];
	}
	return self;
}

- (MADProgressScheduler)scheduler {
	__weak MADProgressTestScheduler *weakSelf = self;
	return ^(NSTimeInterval delay, dispatch_block_t work) {
		MADProgressTestScheduler *strongSelf = weakSelf;
		if (strongSelf == nil || work == nil) return;
		@synchronized (strongSelf) {
			[strongSelf.dueTimes addObject:@(strongSelf.now + MAX(0.0, delay))];
			[strongSelf.blocks addObject:[work copy]];
		}
	};
}

- (MADProgressClock)clock {
	__weak MADProgressTestScheduler *weakSelf = self;
	return ^NSTimeInterval {
		MADProgressTestScheduler *strongSelf = weakSelf;
		return strongSelf != nil ? strongSelf.now : 0;
	};
}

- (NSUInteger)pendingCount {
	@synchronized (self) {
		return self.blocks.count;
	}
}

- (void)runDueBlocks {
	for (;;) {
		dispatch_block_t work = nil;
		@synchronized (self) {
			NSUInteger found = NSNotFound;
			for (NSUInteger i = 0; i < self.blocks.count; i++) {
				if (self.dueTimes[i].doubleValue <= self.now) { found = i; break; }
			}
			if (found != NSNotFound) {
				work = self.blocks[found];
				[self.blocks removeObjectAtIndex:found];
				[self.dueTimes removeObjectAtIndex:found];
			}
		}
		if (work == nil) break;
		work();
	}
}

@end

#pragma mark - Interactive navigation benchmark support

static NSMutableArray<NSNumber *> *gMADBenchMoveTimesMs;
static NSMutableArray<NSNumber *> *gMADBenchMovePages;
static NSMutableArray<NSNumber *> *gMADBenchEventTimesMs;
static NSMutableArray<NSNumber *> *gMADBenchEventPages;
static NSMutableArray<NSNumber *> *gMADBenchDeliveredNavigationPages;
static NSMutableArray<NSNumber *> *gMADBenchNavigationReturns;
static NSMutableArray<NSString *> *gMADBenchVisibleControllerIdentities;
static NSMutableArray<NSNumber *> *gMADBenchDrawnPageNumbers;
static NSMutableArray<NSNumber *> *gMADBenchDrawnControllerAddresses;
static NSMutableArray<NSNumber *> *gMADBenchDrawnViewAddresses;
static NSMutableArray<NSNumber *> *gMADBenchDrawnWindowed;
static NSMutableArray<NSNumber *> *gMADBenchDrawnRenderOK;
static NSMutableArray<NSNumber *> *gMADBenchDrawnTimesMs;
static NSMutableArray<NSNumber *> *gMADBenchDrawnDurationsMs;
static NSUInteger gMADBenchLastRequestedIndex;
static NSUInteger gMADBenchObsoleteDrawEvents;
static double gMADBenchPeakFootprintMB;
static NSUInteger gMADBenchLastDrawnPageNumber;
static NSArray<NSString *> *gMADBenchLastDrawnPageTexts;
static NSArray<NSString *> *gMADBenchLastDrawnAggregateTexts;
static NSMutableArray<UIWindow *> *gMAD3E3B4SchedulerHostWindows;
static BOOL gMAD3E3B2ThumbnailRecording;
static NSUInteger gMAD3E3B2ThumbnailCalls;
static NSUInteger gMAD3E3B2ThumbnailNonNilCalls;
static double gMAD3E3B2ThumbnailDurationMs;

static double MADLiveUptimeMs(void);
static double MADLivePhysFootprintMB(void);

static void MAD3E3B2ResetThumbnailRecorders(void) {
	gMAD3E3B2ThumbnailCalls = 0;
	gMAD3E3B2ThumbnailNonNilCalls = 0;
	gMAD3E3B2ThumbnailDurationMs = 0.0;
}

static void MADBenchResetVisibilityRecorders(void) {
	gMADBenchMoveTimesMs = [NSMutableArray array];
	gMADBenchMovePages = [NSMutableArray array];
	gMADBenchEventTimesMs = [NSMutableArray array];
	gMADBenchEventPages = [NSMutableArray array];
	gMADBenchDeliveredNavigationPages = [NSMutableArray array];
	gMADBenchNavigationReturns = [NSMutableArray array];
	gMADBenchVisibleControllerIdentities = [NSMutableArray array];
	gMADBenchDrawnPageNumbers = [NSMutableArray array];
	gMADBenchDrawnControllerAddresses = [NSMutableArray array];
	gMADBenchDrawnViewAddresses = [NSMutableArray array];
	gMADBenchDrawnWindowed = [NSMutableArray array];
	gMADBenchDrawnRenderOK = [NSMutableArray array];
	gMADBenchDrawnTimesMs = [NSMutableArray array];
	gMADBenchDrawnDurationsMs = [NSMutableArray array];
	gMADBenchLastRequestedIndex = NSNotFound;
	gMADBenchObsoleteDrawEvents = 0;
	gMADBenchPeakFootprintMB = MADLivePhysFootprintMB();
	gMADBenchLastDrawnPageNumber = 0;
	gMADBenchLastDrawnPageTexts = nil;
	gMADBenchLastDrawnAggregateTexts = nil;
	MAD3E3B2ResetThumbnailRecorders();
}

static void MADBenchClearVisibilityRecorders(void) {
	gMADBenchMoveTimesMs = nil;
	gMADBenchMovePages = nil;
	gMADBenchEventTimesMs = nil;
	gMADBenchEventPages = nil;
	gMADBenchDeliveredNavigationPages = nil;
	gMADBenchNavigationReturns = nil;
	gMADBenchVisibleControllerIdentities = nil;
	gMADBenchDrawnPageNumbers = nil;
	gMADBenchDrawnControllerAddresses = nil;
	gMADBenchDrawnViewAddresses = nil;
	gMADBenchDrawnWindowed = nil;
	gMADBenchDrawnRenderOK = nil;
	gMADBenchDrawnTimesMs = nil;
	gMADBenchDrawnDurationsMs = nil;
	gMADBenchLastRequestedIndex = NSNotFound;
	gMADBenchObsoleteDrawEvents = 0;
	gMADBenchLastDrawnPageNumber = 0;
	gMADBenchLastDrawnPageTexts = nil;
	gMADBenchLastDrawnAggregateTexts = nil;
}

@interface MADViewerController (MADInteractiveBench)
- (BOOL)madbench_moveToPageAtIndex:(NSUInteger)index;
@end

@implementation MADViewerController (MADInteractiveBench)

- (BOOL)madbench_moveToPageAtIndex:(NSUInteger)index {
	BOOL recording = (gMADBenchMoveTimesMs != nil);
	if (recording) {
		[gMADBenchMoveTimesMs addObject:@([NSProcessInfo processInfo].systemUptime * 1000.0)];
		[gMADBenchMovePages addObject:@(index)];
		gMADBenchLastRequestedIndex = index;
	}
	BOOL moved = [self madbench_moveToPageAtIndex:index];
	if (recording) {
		id visible = [self visiblePageViewController];
		NSUInteger visibleIndex = NSNotFound;
		if ([visible isKindOfClass:[MADDocumentPageController class]]) {
			NSUInteger pageNumber = [(MADDocumentPageController *)visible pageNumber];
			if (pageNumber > 0) visibleIndex = pageNumber - 1;
		}
		[gMADBenchDeliveredNavigationPages addObject:@(visibleIndex)];
		[gMADBenchNavigationReturns addObject:@(moved)];
		[gMADBenchVisibleControllerIdentities addObject:visible != nil ? [NSString stringWithFormat:@"%p", visible] : @""];
	}
	return moved;
}

@end

@interface MADReportPageView (MADVisibleBench)
- (void)madbench_drawRect:(CGRect)rect;
@end

@implementation MADReportPageView (MADVisibleBench)

- (void)madbench_drawRect:(CGRect)rect {
	if (gMADBenchDrawnPageNumbers == nil) {
		[self madbench_drawRect:rect];
		return;
	}
	double drawStartMs = MADLiveUptimeMs();
	[self madbench_drawRect:rect];
	double drawDurationMs = MAX(0.0, MADLiveUptimeMs() - drawStartMs);
	id delegate = self.delegatePage;
	if (![delegate isKindOfClass:[MADDocumentPageController class]]) return;
	NSUInteger pageNumber = [(MADDocumentPageController *)delegate pageNumber];
	// Capture the page representation produced by this exact draw, before any
	// later thumbnail or inspection render can replace the renderer's single-page
	// textRepresentation.
	MADPrintPageRenderer *renderer = [(MADDocumentPageController *)delegate printPageRenderer];
	MADReportPageRepresentation *representation = [renderer.textRepresentation
		pageIndex:(pageNumber > 0 ? pageNumber - 1 : 0)];
	NSMutableArray<NSString *> *drawnTexts = [NSMutableArray array];
	NSMutableArray<NSString *> *drawnAggregates = [NSMutableArray array];
	for (NSDictionary *section in MADUxB1PageSections(representation)) {
		for (NSDictionary *line in section[@"lines"]) {
			NSString *text = line[@"text"];
			if ([text isKindOfClass:[NSString class]]) [drawnTexts addObject:text];
			if ([line[@"kind"] integerValue] == (long long)MADPrintPageElementTypeAggregate) {
				[drawnAggregates addObject:text ?: @""];
			}
		}
	}
	gMADBenchLastDrawnPageNumber = pageNumber;
	gMADBenchLastDrawnPageTexts = [drawnTexts copy];
	gMADBenchLastDrawnAggregateTexts = [drawnAggregates copy];
	[gMADBenchDrawnPageNumbers addObject:@(pageNumber)];
	[gMADBenchDrawnControllerAddresses addObject:@((unsigned long long)(uintptr_t)(__bridge void *)delegate)];
	[gMADBenchDrawnViewAddresses addObject:@((unsigned long long)(uintptr_t)(__bridge void *)self)];
	[gMADBenchDrawnWindowed addObject:@(self.window != nil)];
	[gMADBenchDrawnRenderOK addObject:@(self.renderError == nil)];
	[gMADBenchDrawnTimesMs addObject:@([NSProcessInfo processInfo].systemUptime * 1000.0)];
	[gMADBenchDrawnDurationsMs addObject:@(drawDurationMs)];
	if (gMADBenchLastRequestedIndex != NSNotFound &&
		(pageNumber == 0 || pageNumber - 1 != gMADBenchLastRequestedIndex || self.window == nil)) {
		gMADBenchObsoleteDrawEvents++;
	}
}

@end

@interface MADImageThumbnail (MADStage3E3B2Bench)
+ (nullable instancetype)mad3e3b2_newImageThumbnailWithRenderer:(MADPrintPageRenderer *)renderer;
@end

@implementation MADImageThumbnail (MADStage3E3B2Bench)
+ (nullable instancetype)mad3e3b2_newImageThumbnailWithRenderer:(MADPrintPageRenderer *)renderer {
	double startMs = MADLiveUptimeMs();
	id result = [self mad3e3b2_newImageThumbnailWithRenderer:renderer];
	if (gMAD3E3B2ThumbnailRecording) {
		gMAD3E3B2ThumbnailCalls++;
		if (result != nil) gMAD3E3B2ThumbnailNonNilCalls++;
		gMAD3E3B2ThumbnailDurationMs += MAX(0.0, MADLiveUptimeMs() - startMs);
	}
	return result;
}
@end

@interface MADDisplayLinkBlockTarget : NSObject
@property (nonatomic, copy) void (^block)(CADisplayLink *link);
- (void)fire:(CADisplayLink *)link;
@end

@implementation MADDisplayLinkBlockTarget
- (void)fire:(CADisplayLink *)link {
	if (self.block != nil) self.block(link);
}
@end

static NSDictionary *MADBenchLatencyStatsDetailed(NSArray<NSNumber *> *samplesMs) {
	NSArray<NSNumber *> *sorted = [samplesMs sortedArrayUsingSelector:@selector(compare:)];
	NSUInteger count = sorted.count;
	if (count == 0) return @{ @"count": @0 };
	double p50 = sorted[(NSUInteger)((count - 1) * 50 / 100)].doubleValue;
	double p95 = sorted[(NSUInteger)((count - 1) * 95 / 100)].doubleValue;
	double p99 = sorted[(NSUInteger)((count - 1) * 99 / 100)].doubleValue;
	double worst = sorted.lastObject.doubleValue;
	double sum = 0;
	NSUInteger over33 = 0;
	NSUInteger over50 = 0;
	NSUInteger over100 = 0;
	for (NSNumber *value in sorted) {
		sum += value.doubleValue;
		if (value.doubleValue > 33.0) over33++;
		if (value.doubleValue > 50.0) over50++;
		if (value.doubleValue > 100.0) over100++;
	}
	return @{
		@"count": @(count),
		@"p50Ms": @(p50),
		@"p95Ms": @(p95),
		@"p99Ms": @(p99),
		@"worstMs": @(worst),
		@"meanMs": @(sum / (double)count),
		@"over33ms": @(over33),
		@"over50ms": @(over50),
		@"over100ms": @(over100),
	};
}

@interface MADStatusLabelRefreshTests : XCTestCase
@end

@interface MAD3E3B4TransitionCoordinator : NSObject
@end
@implementation MAD3E3B4TransitionCoordinator
- (BOOL)animateAlongsideTransition:(void (^ _Nullable)(id<UIViewControllerTransitionCoordinatorContext> _Nullable context))animation
						completion:(void (^ _Nullable)(id<UIViewControllerTransitionCoordinatorContext> _Nullable context))completion {
	if (animation != nil) animation(nil);
	if (completion != nil) completion(nil);
	return YES;
}
- (BOOL)animateAlongsideTransitionInView:(UIView *)view
							   animation:(void (^ _Nullable)(id<UIViewControllerTransitionCoordinatorContext> _Nullable context))animation
							  completion:(void (^ _Nullable)(id<UIViewControllerTransitionCoordinatorContext> _Nullable context))completion {
	if (animation != nil) animation(nil);
	if (completion != nil) completion(nil);
	return YES;
}
- (CGAffineTransform)targetTransform { return CGAffineTransformIdentity; }
- (BOOL)isAnimated { return NO; }
- (BOOL)isInteractive { return NO; }
- (BOOL)isCancelled { return NO; }
- (BOOL)initiallyInteractive { return NO; }
- (BOOL)isInterruptible { return NO; }
- (NSTimeInterval)transitionDuration { return 0.0; }
- (NSTimeInterval)percentComplete { return 0.0; }
- (UIModalPresentationStyle)presentationStyle { return UIModalPresentationNone; }
- (nullable UIView *)containerView { return nil; }
- (nullable __kindof UIViewController *)viewControllerForKey:(UITransitionContextViewControllerKey)key { (void)key; return nil; }
@end

@implementation MADStatusLabelRefreshTests

#pragma mark - Helpers

// Runs the main run loop for a while, which is what drains the main-queue hops the reload
// path dispatches through.  A test must never block the main thread waiting on the
// operation: the operation marshals -prepareForQuery onto the main queue, so a blocked
// main thread deadlocks it.
- (void)runMainLoopFor:(NSTimeInterval)seconds {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
	while (deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
}

- (MADTestReloadDocument *)newReloadDocumentWithPages:(NSUInteger)pages {
	NSURL *url = [NSURL fileURLWithPath:
				  [NSTemporaryDirectory() stringByAppendingPathComponent:@"MADStatusLabelRefreshTests.mad"]];
	MADTestReloadDocument *document = [[MADTestReloadDocument alloc] initWithFileURL:url];
	document.testNumberOfPages = pages;
	document.testNumberOfResults = 1234;
	return document;
}

// Pumps the main run loop until the operation finishes, which is what the app's run
// loop does for the same window.  The test thread must pump, never block on the
// operation: the operation marshals -prepareForQuery onto the main queue.
- (void)waitForOperation:(NSOperation *)operation timeout:(NSTimeInterval)timeout {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (operation.isFinished == NO && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
}

- (BOOL)history:(NSArray<NSString *> *)history containsSubstring:(NSString *)substring {
	for (NSString *displayed in history) {
		if ([displayed containsString:substring]) {
			return YES;
		}
	}
	return NO;
}

- (BOOL)waitForLabel:(MADRecordingLabelStatus *)label
   containsSubstring:(NSString *)substring
			 timeout:(NSTimeInterval)timeout {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (deadline.timeIntervalSinceNow > 0) {
		if ([self history:label.displayHistory containsSubstring:substring]) return YES;
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
	return [self history:label.displayHistory containsSubstring:substring];
}

- (NSString *)transcriptForLabel:(MADRecordingLabelStatus *)label
			  formattedPageCount:(NSUInteger)formattedPageCount {
	NSMutableString *report = [[NSMutableString alloc] init];
	[report appendFormat:@"didFormatPage: deliveries: %lu\n", (unsigned long)formattedPageCount];
	[report appendFormat:@"label display history (%lu states):\n", (unsigned long)label.displayHistory.count];
	for (NSString *displayed in label.displayHistory) {
		NSString *oneLine = [displayed stringByReplacingOccurrencesOfString:@"\n" withString:@" / "];
		[report appendFormat:@"  %@\n", oneLine];
	}
	return report;
}

#pragma mark - The label itself

// If this fails, the formatting string never reaches the label's attributed text and no
// amount of operation wiring can put it on screen.
- (void)testFormattingPageMessageReachesTheLabel {
	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];

	XCTAssertTrue([NSThread isMainThread], @"the label contract is exercised from the main thread");
	[label updateRefreshStarted];
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"Refreshing…"],
				  @"a main-thread refresh update was deferred instead of reaching the label");
	XCTAssertTrue([self waitForLabel:label containsSubstring:@"Refreshing…" timeout:2.0],
				  @"the label never displayed the refresh phase");

	[label updateRecordsReadStatusWithNumberOfPagesFormatted:@7];
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"Formatting page 7."],
				  @"a main-thread formatting update was deferred instead of reaching the label");
	XCTAssertTrue([self waitForLabel:label containsSubstring:@"Formatting page 7." timeout:2.0],
				  @"the label never displayed the formatting page message");

	NSLog(@"%@", [self transcriptForLabel:label formattedPageCount:1]);

	NSString *displayed = label.displayHistory.lastObject;
	XCTAssertNotNil(displayed, @"the label was never given attributed text");
	XCTAssertTrue([displayed containsString:@"Formatting page 7."],
				  @"the label displayed '%@', not the formatting message", displayed);
}

#pragma mark - The reload operation's hand-off

// Drives the real MADRefreshOperationReload against a document that posts the format
// notifications, with a viewer stand-in that forwards them to a real label exactly the way
// MADViewerController does.
- (void)testReloadOperationDeliversFormattingPagesToTheLabel {
	MADTestReloadDocument *document = [self newReloadDocumentWithPages:40];
	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = label;

	MADRefreshOperationReload *reload = [[MADRefreshOperationReload alloc] initWithDocument:document
																			viewController:viewer];
	// MADOperationQueue, not a bare NSOperationQueue: MADOperation only leaves its
	// Initialized state (and so only becomes -isReady) on -willEnqueue, which the
	// MADOperationQueue sends.  This is the queue class the viewer's refreshQueue is.
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	[queue addOperation:reload];

	[self waitForOperation:reload timeout:10.0];
	// Let the reload's last dispatches land: -updatePages: is queued after the format,
	// and the label's write is one more main-queue hop behind that.
	[self runMainLoopFor:0.25];

	NSLog(@"%@", [self transcriptForLabel:label formattedPageCount:viewer.formattedPages.count]);

	XCTAssertTrue(reload.isFinished, @"the reload operation did not finish within 10 s");
	XCTAssertGreaterThan(document.formatCallCount, (NSUInteger)0,
						 @"the reload operation never formatted the document");
	XCTAssertTrue(viewer.sawFormattingBegin, @"the formatting phase was never announced");
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"Formatting…"],
				  @"the label never displayed the formatting phase");
	XCTAssertGreaterThan(viewer.formattedPages.count, (NSUInteger)0,
						 @"no didFormatPage: reached the viewer stand-in");
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"Formatting page"],
				  @"the label never displayed a formatting message");
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"1,234 report rows."],
				  @"the label never displayed the records count");
	// The first line is the label's initial placeholder, never given a time string here.
	XCTAssertEqualObjects(label.displayHistory.lastObject, @" \n1,234 report rows.\nPage 1 of 40 pages.",
						  @"the label's final state is not the records count over the page position");
	XCTAssertTrue(viewer.finishedReload, @"finishReload: was never delivered");
}

#pragma mark - Coalescing at report scale

// The app-scale case with the shape of the real thing: 9,212 pages, which the poster's
// own throttle turns into ~1,321 posts, spread over a format window, with the main run
// loop ticking as it does in the app.  The operation forwards a bounded number of
// deliveries -- newest page, floored at the label's own 10 Hz re-render rate -- rather
// than one per post, and the phase message goes out before the format starts, so the
// status line is populated for the whole window and then refined by the page numbers.
- (void)testFormattingProgressIsCoalescedAtReportScale {
	MADTestReloadDocument *document = [self newReloadDocumentWithPages:9212];
	document.testPostInterval = 0.00004;         // ~0.5 s of formatting

	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = label;

	MADRefreshOperationReload *reload = [[MADRefreshOperationReload alloc] initWithDocument:document
																			viewController:viewer];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];

	MADMainThreadHeartbeat *heartbeat = [[MADMainThreadHeartbeat alloc] init];
	[heartbeat start];
	[queue addOperation:reload];
	[self waitForOperation:reload timeout:30.0];
	[self runMainLoopFor:0.25];
	[heartbeat stop];

	NSLog(@"%@", [self transcriptForLabel:label formattedPageCount:viewer.formattedPages.count]);
	NSLog(@"main-thread heartbeats during the format: %lu", (unsigned long)heartbeat.beats);

	XCTAssertTrue(reload.isFinished, @"the reload operation did not finish");

	// The poster's throttle made ~1,321 posts out of 9,212 pages; the operation must
	// coalesce them to one per delivery interval, not forward them one for one.
	XCTAssertLessThan(viewer.formattedPages.count, (NSUInteger)64,
					  @"the formatting progress was delivered one-for-one (no coalescing)");
	XCTAssertGreaterThanOrEqual(viewer.formattedPages.count, (NSUInteger)2,
								@"the formatting progress was not delivered at all");
	// What lands is the newest page, not a stale one.
	XCTAssertGreaterThan(viewer.formattedPages.lastObject.unsignedIntegerValue, (NSUInteger)1000,
						 @"the delivered formatting progress is stale");

	// The run loop kept beating -- the difference between the label being set and the
	// label being shown.
	XCTAssertGreaterThanOrEqual(heartbeat.beats, (NSUInteger)5,
								@"the main run loop was starved during the format");

	// The phase message is the first thing on the line, before any page number: the
	// status line is populated from the start of the format, not from the first post.
	NSUInteger phaseIndex = [label.displayHistory indexOfObjectPassingTest:^BOOL(NSString *displayed, NSUInteger __unused idx, BOOL * __unused stop) {
		return [displayed containsString:@"Formatting…"];
	}];
	NSUInteger pageIndex = [label.displayHistory indexOfObjectPassingTest:^BOOL(NSString *displayed, NSUInteger __unused idx, BOOL * __unused stop) {
		return [displayed containsString:@"Formatting page"];
	}];
	XCTAssertNotEqual(phaseIndex, (NSUInteger)NSNotFound, @"the formatting phase never displayed");
	XCTAssertNotEqual(pageIndex, (NSUInteger)NSNotFound, @"no formatting page number displayed");
	XCTAssertLessThan(phaseIndex, pageIndex, @"the page numbers preceded the phase message");

	// The page position is still the label's last word, and the formatting deliveries
	// never land after it.
	XCTAssertEqualObjects(label.displayHistory.lastObject, @" \n1,234 report rows.\nPage 1 of 9,212 pages.",
						  @"the label's final state is not the records count over the page position");
}

#pragma mark - Drawn, not merely set

// Renders the label's current backing store (whatever it last drew) as pixels.
- (NSData *)renderedPixelsOfView:(UIView *)view {
	UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:view.bounds.size];
	UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
		[view.layer renderInContext:context.CGContext];
	}];
	return UIImagePNGRepresentation(image);
}

// What the user sees: the label's text is set, but the screen does not change during the
// format.  The tests above record what the label is told; this renders it.  The label goes
// in a window, gets the app's own update calls with a run loop turn between them, and the
// drawn pixels have to differ -- a label that is set but never redrawn looks exactly like
// this failing.  The last step is a control: a fresh immutable string must change the
// pixels, so a failure above cannot be blamed on the harness not rendering at all.
- (void)testFormattingProgressIsDrawnWhilePagesFormat {
	UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
	UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
									: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
	window.frame = CGRectMake(0, 0, 320, 44);

	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	[window addSubview:label];
	[window makeKeyAndVisible];
	[self runMainLoopFor:0.2];

	[label updateRecordsReadStatusWithNumberOfPagesFormatted:@1];
	[self runMainLoopFor:0.2];
	NSData *firstPage = [self renderedPixelsOfView:label];

	[label updateRecordsReadStatusWithNumberOfPagesFormatted:@2];
	[self runMainLoopFor:0.2];
	NSData *secondPage = [self renderedPixelsOfView:label];

	label.attributedText = [[NSAttributedString alloc] initWithString:@"control"];
	[self runMainLoopFor:0.2];
	NSData *control = [self renderedPixelsOfView:label];

	window.hidden = YES;

	XCTAssertNotNil(firstPage, @"nothing rendered");
	XCTAssertNotEqualObjects(firstPage, control, @"the harness cannot see label redraws at all");
	XCTAssertNotEqualObjects(firstPage, secondPage,
							 @"the formatting page update was set but never drawn");
}

#pragma mark - Error visibility

- (void)testErrorStatusStaysVisibleUntilClearedAndExposesDetail {
	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	NSString *message = NSLocalizedString(@"Could not render the report.", nil);
	NSString *detail = @"The aggregate 'amount' could not be calculated.";

	[label displayErrorStatus:message detail:detail];
	XCTAssertTrue(label.isDisplayingErrorStatus);
	XCTAssertEqualObjects(label.attributedText.string, message);
	XCTAssertEqualObjects(label.accessibilityLabel, message);
	XCTAssertEqualObjects(label.accessibilityValue, detail);

	// A late progress delivery from the failing run must not erase the error.
	[label updateRecordsReadStatusWithNumberOfRecordsRead:@(42)];
	[label updateStatusWithTime:@"Updated just now."];
	XCTAssertEqualObjects(label.attributedText.string, message);
	XCTAssertTrue(label.isDisplayingErrorStatus);

	[label clearErrorStatus];
	XCTAssertFalse(label.isDisplayingErrorStatus);
	XCTAssertNil(label.accessibilityLabel);
	XCTAssertNil(label.accessibilityValue);

	[label updateStatusWithTime:@"Updated just now."];
	[label updateRecordsReadStatusWithNumberOfRecordsRead:@(42)];
	[label updatePageStatus:MADReportPositionMake(0, 2)];
	XCTAssertTrue([label.attributedText.string containsString:@"Updated just now."]);
	XCTAssertTrue([label.attributedText.string containsString:@"42"]);
}

- (void)testViewerErrorStatusesDistinguishRefreshRenderAndCancellation {
	NSError *cancel = [NSError errorWithDomain:MADOperationRefreshErrorDomain
										   code:MADOperationRefreshErrorCancelled
									   userInfo:@{ NSLocalizedDescriptionKey: @"The refresh was cancelled." }];
	NSError *failure = [NSError errorWithDomain:@"MADTest" code:1 userInfo:@{
		NSLocalizedDescriptionKey: @"Database unavailable",
		NSLocalizedFailureReasonErrorKey: @"The server did not respond."
	}];
	NSError *render = [NSError errorWithDomain:MADReportRenderErrorDomain
										   code:MADReportRenderErrorPageBuildFailed
									   userInfo:@{ NSLocalizedDescriptionKey: @"The aggregate could not be calculated." }];

	XCTAssertTrue([MADViewerController isRefreshCancellationError:cancel]);
	XCTAssertFalse([MADViewerController isRefreshCancellationError:failure]);
	XCTAssertFalse([MADViewerController isRefreshCancellationError:render]);
	XCTAssertEqualObjects([MADViewerController errorDetailForError:failure fallback:@"fallback"],
						  @"Database unavailable — The server did not respond.");
	XCTAssertEqualObjects([MADViewerController errorDetailForError:nil fallback:@"fallback"], @"fallback");
	XCTAssertEqualObjects([MADViewerController renderFailureStatusMessage],
						  NSLocalizedString(@"Could not render the report.", nil));

	NSLocale *en = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	NSLocale *de = [NSLocale localeWithLocaleIdentifier:@"de_DE"];
	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1765841700.0];
	NSString *enDate = [MADViewerController formattedRefreshDate:date locale:en];
	NSString *deDate = [MADViewerController formattedRefreshDate:date locale:de];
	XCTAssertGreaterThan(enDate.length, 0);
	XCTAssertNotEqualObjects(enDate, deDate, @"The refresh date must use the requested locale");

	XCTAssertEqualObjects([MADViewerController refreshFailureStatusForPreviousResult:NO
																previousRefreshDate:nil
																			locale:en],
						  NSLocalizedString(@"Refresh failed.", nil));
	NSString *failureFormat = NSLocalizedString(@"Showing previous result — refresh failed · Refreshed %1$@", nil);
	NSString *expectedFailure = [[NSString alloc] initWithFormat:failureFormat locale:en, enDate];
	XCTAssertEqualObjects([MADViewerController refreshFailureStatusForPreviousResult:YES
																previousRefreshDate:date
																			locale:en],
						  expectedFailure);
	XCTAssertEqualObjects([MADViewerController refreshFailureStatusForPreviousResult:YES
																previousRefreshDate:nil
																			locale:en],
						  NSLocalizedString(@"Showing previous result — refresh failed · Refresh time unavailable", nil));

	XCTAssertEqualObjects([MADViewerController refreshCancellationStatusForPreviousResult:NO
																	 previousRefreshDate:nil
																				 locale:en],
						  NSLocalizedString(@"Refresh cancelled.", nil));
	NSString *cancelFormat = NSLocalizedString(@"Showing previous result — refresh cancelled · Refreshed %1$@", nil);
	NSString *expectedCancel = [[NSString alloc] initWithFormat:cancelFormat locale:en, enDate];
	XCTAssertEqualObjects([MADViewerController refreshCancellationStatusForPreviousResult:YES
																	 previousRefreshDate:date
																				 locale:en],
						  expectedCancel);

	NSString *germanDateStatus = [MADViewerController refreshFailureStatusForPreviousResult:YES
																	   previousRefreshDate:date
																				   locale:de];
	XCTAssertTrue([germanDateStatus containsString:deDate]);
}

- (void)testViewerRefreshAndRenderFailuresUpdateStatusWithoutAlertingOffscreen {
	NSString *filename = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mad"] ?: @"status-test.mad";
	NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
				  URLByAppendingPathComponent:filename];
	MADocument *document = [[MADocument alloc] initWithFileURL:url];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	viewer.labelStatus = label;

	NSError *cancel = [NSError errorWithDomain:MADOperationRefreshErrorDomain
										   code:MADOperationRefreshErrorCancelled
									   userInfo:@{ NSLocalizedDescriptionKey: @"The refresh was cancelled." }];
	[viewer operationDidFinish:nil errors:@[cancel]];
	[self runMainLoopFor:0.1];
	XCTAssertEqualObjects(label.attributedText.string, NSLocalizedString(@"Refresh cancelled.", nil));
	XCTAssertTrue(label.isDisplayingErrorStatus);
	XCTAssertNil(label.accessibilityValue);

	NSError *failure = [NSError errorWithDomain:@"MADTest" code:1 userInfo:@{
		NSLocalizedDescriptionKey: @"Database unavailable",
		NSLocalizedFailureReasonErrorKey: @"The server did not respond."
	}];
	[viewer operationDidFinish:nil errors:@[failure]];
	[self runMainLoopFor:0.1];
	XCTAssertEqualObjects(label.attributedText.string, NSLocalizedString(@"Refresh failed.", nil));
	XCTAssertEqualObjects(label.accessibilityLabel, NSLocalizedString(@"Refresh failed.", nil));
	XCTAssertEqualObjects(label.accessibilityValue, @"Database unavailable — The server did not respond.");

	NSError *render = [NSError errorWithDomain:MADReportRenderErrorDomain
										   code:MADReportRenderErrorPageBuildFailed
									   userInfo:@{ NSLocalizedDescriptionKey: @"The aggregate could not be calculated." }];
	[viewer documentPageController:nil didFailToRenderPage:2 error:render];
	[self runMainLoopFor:0.1];
	XCTAssertEqualObjects(label.attributedText.string, NSLocalizedString(@"Could not render the report.", nil));
	XCTAssertEqualObjects(label.accessibilityLabel, NSLocalizedString(@"Could not render the report.", nil));
	XCTAssertEqualObjects(label.accessibilityValue, @"The aggregate could not be calculated.");
	XCTAssertTrue(label.isDisplayingErrorStatus);

	// No document is open: the warning must not persist and later failures are ignored.
	[viewer setDocument:nil];
	XCTAssertFalse(label.isDisplayingErrorStatus);
	XCTAssertNil(label.accessibilityValue);
	[viewer documentPageController:nil didFailToRenderPage:1 error:render];
	[self runMainLoopFor:0.1];
	XCTAssertFalse(label.isDisplayingErrorStatus);
	XCTAssertNil(label.accessibilityValue);
}

- (void)testViewerRenderFailurePresentsVisibleAlertOnScreen {
	NSString *filename = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mad"] ?: @"alert-test.mad";
	NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
				  URLByAppendingPathComponent:filename];
	MADocument *document = [[MADocument alloc] initWithFileURL:url];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADViewerController *viewer = [MADViewerController newViewerController:document];

	UIWindowScene *scene = nil;
	for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
		if ([candidate isKindOfClass:[UIWindowScene class]]) {
			scene = (UIWindowScene *)candidate;
			break;
		}
	}
	UIWindow *window = scene != nil
		? [[UIWindow alloc] initWithWindowScene:scene]
		: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
	window.frame = CGRectMake(0, 0, 390, 844);
	MADTestHostController *host = [[MADTestHostController alloc] init];
	window.rootViewController = host;
	window.hidden = NO;
	[window makeKeyAndVisible];
	[host loadViewIfNeeded];
	[host addChildViewController:viewer];
	[viewer loadViewIfNeeded];
	viewer.view.frame = host.view.bounds;
	[host.view addSubview:viewer.view];
	[viewer didMoveToParentViewController:host];
	[self runMainLoopFor:0.2];

	NSError *render = [NSError errorWithDomain:MADReportRenderErrorDomain
										   code:MADReportRenderErrorPageBuildFailed
									   userInfo:@{ NSLocalizedDescriptionKey: @"The aggregate could not be calculated." }];
	[viewer documentPageController:nil didFailToRenderPage:2 error:render];
	[self runMainLoopFor:0.6];

	XCTAssertTrue([viewer.presentedViewController isKindOfClass:[UIAlertController class]],
				  @"render failure must present a visible alert");
	UIAlertController *alert = (UIAlertController *)viewer.presentedViewController;
	XCTAssertEqualObjects(alert.title, NSLocalizedString(@"Could not render the report.", nil));
	XCTAssertEqualObjects(alert.message, @"The aggregate could not be calculated.");
	XCTAssertEqual(alert.actions.count, 1u);
	XCTAssertEqualObjects(alert.actions.firstObject.title, NSLocalizedString(@"OK", nil));

	[viewer dismissViewControllerAnimated:NO completion:nil];
	[self runMainLoopFor:0.2];
	window.hidden = YES;
}

- (void)testReportPageViewReportsRenderFailureAndMarksPageFailed {
	NSError *failure = [NSError errorWithDomain:MADReportRenderErrorDomain
										   code:MADReportRenderErrorPageBuildFailed
									   userInfo:@{ NSLocalizedDescriptionKey: @"The aggregate could not be calculated." }];
	MADTestFailingRenderer *renderer = [[MADTestFailingRenderer alloc] init];
	renderer.failure = failure;
	MADTestPageDelegate *delegate = [[MADTestPageDelegate alloc] init];
	delegate.pageNumber = 1;
	delegate.renderer = renderer;
	delegate.thumbnailURL = [NSURL fileURLWithPath:@"/tmp/mad-test-thumbnail.png"];
	delegate.documentURL = [NSURL fileURLWithPath:@"/tmp/mad-test-document.mad"];

	MADReportPageView *pageView = [[MADReportPageView alloc] initWithFrame:CGRectMake(0, 0, 200, 200)];
	pageView.delegatePage = delegate;
	UIGraphicsBeginImageContextWithOptions(pageView.bounds.size, YES, 1.0);
	[pageView drawRect:pageView.bounds];
	UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();

	XCTAssertNotNil(image);
	XCTAssertEqual(renderer.drawCalls, (NSUInteger)1);
	XCTAssertEqual(delegate.failureCount, (NSUInteger)1);
	XCTAssertEqual(delegate.failedPageNumber, (NSUInteger)1);
	XCTAssertEqualObjects(delegate.failedError.domain, MADReportRenderErrorDomain);
	XCTAssertEqual(delegate.failedError.code, MADReportRenderErrorPageBuildFailed);
	XCTAssertNotNil(pageView.renderError);
	XCTAssertEqualObjects(pageView.renderError.domain, MADReportRenderErrorDomain);
	XCTAssertEqualObjects(pageView.accessibilityLabel,
						  NSLocalizedString(@"The report page could not be rendered.", nil));
	XCTAssertEqualObjects(pageView.accessibilityValue, @"The aggregate could not be calculated.");

	// Redrawing the same failing page must not spam the delegate.
	UIGraphicsBeginImageContextWithOptions(pageView.bounds.size, YES, 1.0);
	[pageView drawRect:pageView.bounds];
	UIGraphicsEndImageContext();
	XCTAssertEqual(renderer.drawCalls, (NSUInteger)2);
	XCTAssertEqual(delegate.failureCount, (NSUInteger)1);
}

- (void)testDocumentPageControllerForwardsRenderFailureToPrintingDelegate {
	NSString *filename = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mad"] ?: @"page-test.mad";
	NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
				  URLByAppendingPathComponent:filename];
	MADocument *document = [[MADocument alloc] initWithFileURL:url];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];

	NSError *failure = [NSError errorWithDomain:MADReportRenderErrorDomain
										   code:MADReportRenderErrorPageBuildFailed
									   userInfo:@{ NSLocalizedDescriptionKey: @"The aggregate could not be calculated." }];
	MADTestFailingRenderer *renderer = [[MADTestFailingRenderer alloc] init];
	renderer.failure = failure;
	MADTestPrintingDelegate *printingDelegate = [[MADTestPrintingDelegate alloc] init];
	printingDelegate.renderer = renderer;

	MADPageViewAttributes *attributes = [[MADPageViewAttributes alloc] initWithCurrentPage:1
																					total:1
																					 size:document.paperSize];
	MADDocumentPageController *pageController = [MADDocumentPageController newDocumentPageController:document
																					pageAttributes:attributes];
	pageController.delegate = printingDelegate;
	[pageController loadViewIfNeeded];
	UIView *documentView = pageController.documentView;
	XCTAssertNotNil(documentView);

	UIGraphicsBeginImageContextWithOptions(documentView.bounds.size, YES, 1.0);
	[(MADReportPageView *)documentView drawRect:documentView.bounds];
	UIGraphicsEndImageContext();

	XCTAssertEqual(printingDelegate.failureCount, (NSUInteger)1);
	XCTAssertEqual(printingDelegate.failedPageNumber, (NSUInteger)1);
	XCTAssertEqualObjects(printingDelegate.failedError.domain, MADReportRenderErrorDomain);
	XCTAssertEqual(printingDelegate.failedError.code, MADReportRenderErrorPageBuildFailed);
}

- (void)testPrintRendererRecordsVoidDrawFailureAndViewerSurfacesIt {
	NSError *failure = [NSError errorWithDomain:MADReportRenderErrorDomain
										   code:MADReportRenderErrorPageBuildFailed
									   userInfo:@{ NSLocalizedDescriptionKey: @"The aggregate could not be calculated." }];
	MADTestFailingBuildRenderer *renderer = [[MADTestFailingBuildRenderer alloc] init];
	renderer.failure = failure;

	// The UIKit variable callback is void; the renderer records the error itself.
	UIGraphicsBeginImageContextWithOptions(CGSizeMake(10, 10), YES, 1.0);
	[renderer drawPageAtIndex:(NSInteger)0 inRect:CGRectMake(0, 0, 10, 10)];
	UIGraphicsEndImageContext();
	XCTAssertNotNil(renderer.renderError);
	XCTAssertEqualObjects(renderer.renderError.domain, MADReportRenderErrorDomain);
	XCTAssertEqual(renderer.renderError.code, MADReportRenderErrorPageBuildFailed);
	XCTAssertEqualObjects(renderer.renderError.localizedDescription, @"The aggregate could not be calculated.");

	NSString *filename = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mad"] ?: @"print-alert-test.mad";
	NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
				  URLByAppendingPathComponent:filename];
	MADocument *document = [[MADocument alloc] initWithFileURL:url];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADViewerController *viewer = [MADViewerController newViewerController:document];

	UIWindowScene *scene = nil;
	for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
		if ([candidate isKindOfClass:[UIWindowScene class]]) {
			scene = (UIWindowScene *)candidate;
			break;
		}
	}
	UIWindow *window = scene != nil
		? [[UIWindow alloc] initWithWindowScene:scene]
		: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
	window.frame = CGRectMake(0, 0, 390, 844);
	MADTestHostController *host = [[MADTestHostController alloc] init];
	window.rootViewController = host;
	window.hidden = NO;
	[window makeKeyAndVisible];
	[host loadViewIfNeeded];
	[host addChildViewController:viewer];
	[viewer loadViewIfNeeded];
	viewer.view.frame = host.view.bounds;
	[host.view addSubview:viewer.view];
	[viewer didMoveToParentViewController:host];
	[self runMainLoopFor:0.2];

	// A plain cancellation (no job error, no renderer failure) presents nothing.
	[viewer reportPrintFailureWithError:nil renderer:nil];
	[self runMainLoopFor:0.2];
	XCTAssertNil(viewer.presentedViewController, @"cancelling print must not present an error");

	// A recorded page-build failure is surfaced to the user.
	[viewer reportPrintFailureWithError:nil renderer:renderer];
	[self runMainLoopFor:0.6];
	XCTAssertTrue([viewer.presentedViewController isKindOfClass:[UIAlertController class]],
				  @"print renderer failure must present a visible alert");
	UIAlertController *alert = (UIAlertController *)viewer.presentedViewController;
	XCTAssertEqualObjects(alert.title, NSLocalizedString(@"Could Not Print Report", nil));
	XCTAssertEqualObjects(alert.message, @"The aggregate could not be calculated.");
	XCTAssertEqual(alert.actions.count, 1u);
	[viewer dismissViewControllerAnimated:NO completion:nil];
	[self runMainLoopFor:0.2];

	// A print-job completion error is also surfaced.
	NSError *jobError = [NSError errorWithDomain:@"UIPrintErrorDomain" code:4
										userInfo:@{ NSLocalizedDescriptionKey: @"No printer is available." }];
	[viewer reportPrintFailureWithError:jobError renderer:nil];
	[self runMainLoopFor:0.6];
	XCTAssertTrue([viewer.presentedViewController isKindOfClass:[UIAlertController class]],
				  @"print completion error must present a visible alert");
	UIAlertController *jobAlert = (UIAlertController *)viewer.presentedViewController;
	XCTAssertEqualObjects(jobAlert.title, NSLocalizedString(@"Could Not Print Report", nil));
	XCTAssertEqualObjects(jobAlert.message, @"No printer is available.");
	[viewer dismissViewControllerAnimated:NO completion:nil];
	[self runMainLoopFor:0.2];
	window.hidden = YES;
}

- (void)testAggregateEditorOpeningFormulaInputDoesNotMutateOrNotify {
	NSString *filename = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mad"] ?: @"aggregate-editor-test.mad";
	NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
				  URLByAppendingPathComponent:filename];
	MADocument *document = [[MADocument alloc] initWithFileURL:url];
	RptqStoreContext *context = document.storeContext;
	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:0];
	formula.name = @"Margin";
	formula.source = @"amount * 2";
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:0];
	aggregate.functionType = MTAggregateFunctionTypeSum;
	aggregate.groupType = MTAggregateGroupByTypeReport;
	aggregate.groupNumber = 0;
	aggregate.aggregateFunction = formula;

	MTDocumentObjectNewAggregateViewController *controller =
		[[MTDocumentObjectNewAggregateViewController alloc] initWithStyle:UITableViewStyleGrouped];
	controller.document = document;
	MADTestAggregateDelegateSpy *spy = [[MADTestAggregateDelegateSpy alloc] init];
	controller.aggregateDelegate = spy;
	[controller setAggregateObjectToEdit:aggregate];
	XCTAssertEqual(controller.aggregateInputType, MTAggregateFunctionInputTypeFormula);
	XCTAssertEqual(controller.formulaObjectID, formula.identifier);
	XCTAssertEqual(controller.fieldObjectID, 0);

	NSUInteger revisionBefore = context.changeRevision;
	[controller loadViewIfNeeded];
	[controller viewWillAppear:NO];
	XCTAssertEqual(spy.calls, (NSUInteger)0, @"opening must not notify the delegate");
	XCTAssertEqual(context.changeRevision, revisionBefore, @"opening must not mutate the store");
	XCTAssertEqual(aggregate.aggregateFunction, formula, @"opening keeps the formula input");
	XCTAssertNil(aggregate.aggregateField);

	// A user function change notifies with the preserved formula input.
	[controller didSelectFunction:MTAggregateFunctionTypeSum];
	XCTAssertEqual(spy.calls, (NSUInteger)1);
	XCTAssertEqual(spy.lastInputType, MTAggregateFunctionInputTypeFormula);
	XCTAssertEqual(spy.lastInputObject, formula.identifier);
	XCTAssertEqual(spy.lastFunctionType, MTAggregateFunctionTypeSum);

	// Choosing a field is an explicit input-type change.
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:0];
	[controller tableViewControllerChooseFieldDidFinish:nil withFieldID:field.identifier];
	XCTAssertEqual(controller.aggregateInputType, MTAggregateFunctionInputTypeField);
	XCTAssertEqual(controller.fieldObjectID, field.identifier);
	XCTAssertEqual(controller.formulaObjectID, 0);
	XCTAssertEqual(spy.calls, (NSUInteger)2);
	XCTAssertEqual(spy.lastInputType, MTAggregateFunctionInputTypeField);
	XCTAssertEqual(spy.lastInputObject, field.identifier);

	// A field-linked aggregate opens as field input and still does not notify.
	aggregate.aggregateFunction = nil;
	aggregate.aggregateField = field;
	MADTestAggregateDelegateSpy *fieldSpy = [[MADTestAggregateDelegateSpy alloc] init];
	controller.aggregateDelegate = fieldSpy;
	[controller setAggregateObjectToEdit:aggregate];
	[controller viewWillAppear:NO];
	XCTAssertEqual(controller.aggregateInputType, MTAggregateFunctionInputTypeField);
	XCTAssertEqual(controller.fieldObjectID, field.identifier);
	XCTAssertEqual(controller.formulaObjectID, 0);
	XCTAssertEqual(fieldSpy.calls, (NSUInteger)0);
}

#pragma mark - MADProgressTracker (deterministic scheduler/clock)

- (void)testProgressTrackerCoalescesBurstWithStalledUI {
	MADProgressTestScheduler *scheduler = [[MADProgressTestScheduler alloc] init];
	MADProgressTracker *tracker = [[MADProgressTracker alloc] initWithMinimumInterval:(1.0 / 30.0)
																			scheduler:[scheduler scheduler]
																				clock:[scheduler clock]];
	NSMutableArray<NSNumber *> *delivered = [NSMutableArray array];
	tracker.deliveryHandler = ^(NSUInteger value) { [delivered addObject:@(value)]; };

	for (NSUInteger value = 1; value <= 10000; value++) {
		[tracker updateValue:value];
	}
	// The UI is stalled: ten thousand source updates became one pending delivery,
	// and the newest value waits for the single scheduled block.
	XCTAssertEqual(tracker.updatesReceivedCount, (NSUInteger)10000);
	XCTAssertEqual(tracker.scheduledDeliveryCount, (NSUInteger)1);
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)1);
	XCTAssertEqual(delivered.count, (NSUInteger)0);
	XCTAssertEqual(tracker.deliveredCount, (NSUInteger)0);

	[scheduler runDueBlocks];
	XCTAssertEqualObjects(delivered, @[@10000]);
	XCTAssertEqual(tracker.deliveredCount, (NSUInteger)1);
	XCTAssertEqual(tracker.lastDeliveredValue, (NSUInteger)10000);
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)0);

	// A later burst within the rate interval coalesces into one future delivery.
	[tracker updateValue:10001];
	[tracker updateValue:10002];
	[tracker updateValue:10003];
	XCTAssertEqual(tracker.scheduledDeliveryCount, (NSUInteger)2);
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)1);
	XCTAssertEqual(delivered.count, (NSUInteger)1);
	XCTAssertEqual([scheduler.dueTimes.firstObject doubleValue], scheduler.now + (1.0 / 30.0));

	scheduler.now += (1.0 / 30.0) + 1e-6;
	[scheduler runDueBlocks];
	XCTAssertEqualObjects(delivered, (@[@10000, @10003]));
	XCTAssertEqual(tracker.deliveredCount, (NSUInteger)2);
}

- (void)testProgressTrackerTerminalValueIsImmediateAndOnce {
	MADProgressTestScheduler *scheduler = [[MADProgressTestScheduler alloc] init];
	MADProgressTracker *tracker = [[MADProgressTracker alloc] initWithMinimumInterval:(1.0 / 30.0)
																			scheduler:[scheduler scheduler]
																				clock:[scheduler clock]];
	NSMutableArray<NSNumber *> *delivered = [NSMutableArray array];
	tracker.deliveryHandler = ^(NSUInteger value) { [delivered addObject:@(value)]; };

	[tracker updateValue:120];
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)1);
	[tracker finishWithValue:500];
	XCTAssertTrue(tracker.isFinished);
	XCTAssertEqual(tracker.terminalDeliveryCount, (NSUInteger)1);
	// A pending intermediate block may still exist, but the terminal state is
	// scheduled as a separate immediate delivery.
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)2);

	// Any stale pending block is ignored, and the terminal value is delivered once.
	[scheduler runDueBlocks];
	XCTAssertEqualObjects(delivered, @[@500]);
	XCTAssertEqual(tracker.terminalDeliveryCount, (NSUInteger)1);
	XCTAssertEqual(tracker.deliveredCount, (NSUInteger)0,
				   @"deliveredCount counts intermediate coalesced deliveries");
	XCTAssertEqual(tracker.lastDeliveredValue, (NSUInteger)500);
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)0);

	[tracker updateValue:999];
	[tracker finishWithValue:1234];
	XCTAssertEqualObjects(delivered, @[@500]);
	XCTAssertEqual(tracker.updatesReceivedCount, (NSUInteger)1);
	XCTAssertEqual(tracker.terminalDeliveryCount, (NSUInteger)1);
}

- (void)testProgressTrackerCancelDropsPendingAndIgnoresLaterUpdates {
	MADProgressTestScheduler *scheduler = [[MADProgressTestScheduler alloc] init];
	MADProgressTracker *tracker = [[MADProgressTracker alloc] initWithMinimumInterval:(1.0 / 30.0)
																			scheduler:[scheduler scheduler]
																				clock:[scheduler clock]];
	NSMutableArray<NSNumber *> *delivered = [NSMutableArray array];
	tracker.deliveryHandler = ^(NSUInteger value) { [delivered addObject:@(value)]; };

	[tracker updateValue:7];
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)1);
	[tracker cancel];
	XCTAssertTrue(tracker.isFinished);
	XCTAssertEqual(tracker.deliveredCount, (NSUInteger)0);
	XCTAssertEqual(tracker.terminalDeliveryCount, (NSUInteger)0);
	[scheduler runDueBlocks];
	XCTAssertEqual(delivered.count, (NSUInteger)0);
	[tracker updateValue:99];
	[tracker finishWithValue:100];
	XCTAssertEqual(delivered.count, (NSUInteger)0);
	XCTAssertEqual(tracker.updatesReceivedCount, (NSUInteger)1);
}

- (void)testProgressTrackerRateLimitsSustainedBurstAndKeepsSpacing {
	MADProgressTestScheduler *scheduler = [[MADProgressTestScheduler alloc] init];
	MADProgressTracker *tracker = [[MADProgressTracker alloc] initWithMinimumInterval:(1.0 / 30.0)
																			scheduler:[scheduler scheduler]
																				clock:[scheduler clock]];
	NSMutableArray<NSNumber *> *deliveryTimes = [NSMutableArray array];
	NSMutableArray<NSNumber *> *delivered = [NSMutableArray array];
	__block NSTimeInterval now = 100.0;
	tracker.deliveryHandler = ^(NSUInteger value) {
		[delivered addObject:@(value)];
		[deliveryTimes addObject:@(now)];
	};

	NSUInteger lastValue = 0;
	for (NSUInteger step = 0; step < 1000; step++) {
		scheduler.now = 100.0 + step * 0.001;
		now = scheduler.now;
		lastValue = step + 1;
		[tracker updateValue:lastValue];
		XCTAssertLessThanOrEqual(scheduler.pendingCount, (NSUInteger)1,
								 @"more than one UI delivery was pending");
		[scheduler runDueBlocks];
	}
	XCTAssertGreaterThanOrEqual(delivered.count, (NSUInteger)2);
	XCTAssertLessThanOrEqual(delivered.count, (NSUInteger)32,
							 @"1000 updates over one second delivered more than ~30 Hz");
	// The newest update is still pending at the end of the burst: it waits for the
	// rate floor instead of being delivered early.
	XCTAssertEqual(scheduler.pendingCount, (NSUInteger)1);
	XCTAssertLessThan(delivered.lastObject.unsignedIntegerValue, lastValue);
	scheduler.now += (1.0 / 30.0) + 1e-6;
	now = scheduler.now;
	[scheduler runDueBlocks];
	XCTAssertEqualObjects(delivered.lastObject, @(lastValue));
	XCTAssertLessThanOrEqual(delivered.count, (NSUInteger)33);
	for (NSUInteger i = 1; i < deliveryTimes.count; i++) {
		NSTimeInterval gap = deliveryTimes[i].doubleValue - deliveryTimes[i - 1].doubleValue;
		XCTAssertGreaterThanOrEqual(gap + 1e-9, (1.0 / 30.0) - 1e-6,
									@"deliveries arrived faster than the minimum interval");
	}
}

#pragma mark - Row acquisition progress

- (void)testOperationRefreshReloadFiltersOtherDatabaseRowsAndDeliversLatestOnce {
	MADProgressProgressDocument *document = [[MADProgressProgressDocument alloc]
		initWithFileURL:[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"row-progress.mad"]]];
	NSObject *ownDatabase = [[NSObject alloc] init];
	NSObject *foreignDatabase = [[NSObject alloc] init];
	document.progressDatabase = ownDatabase;
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];

	MADOperationRefreshReload *operation = [[MADOperationRefreshReload alloc] initWithDocument:document
																			 viewController:viewer
																		 databaseConnection:nil];
	NSDictionary *ownInfo = @{ MADDatabaseNumberOfRowsReadKey: @(10) };
	NSDictionary *foreignInfo = @{ MADDatabaseNumberOfRowsReadKey: @(999) };
	[operation reportDocumentDidReadRows:[NSNotification notificationWithName:MADNotificationDidReadRowsName
																		 object:ownDatabase
																	   userInfo:ownInfo]];
	XCTAssertEqual(operation.rowsReceivedCount, (NSUInteger)1);
	XCTAssertEqualObjects(viewer.recordedRecords, @[@10]);
	XCTAssertTrue([self history:viewer.label.displayHistory containsSubstring:@"10 report rows"]);

	// Another document's database notification must not contaminate this run.
	[operation reportDocumentDidReadRows:[NSNotification notificationWithName:MADNotificationDidReadRowsName
																		 object:foreignDatabase
																	   userInfo:foreignInfo]];
	XCTAssertEqual(operation.rowsReceivedCount, (NSUInteger)1);
	XCTAssertFalse([self history:viewer.label.displayHistory containsSubstring:@"999"]);

	// A burst coalesces; the final partial batch is delivered immediately by the
	// terminal finish and replaces the pending intermediate delivery.
	for (NSUInteger i = 1; i <= 500; i++) {
		[operation reportDocumentDidReadRows:[NSNotification notificationWithName:MADNotificationDidReadRowsName
																			 object:ownDatabase
																		   userInfo:@{ MADDatabaseNumberOfRowsReadKey: @(i) }]];
	}
	XCTAssertEqual(operation.rowsReceivedCount, (NSUInteger)501);
	XCTAssertLessThanOrEqual(operation.rowDeliveriesScheduled, (NSUInteger)3,
							 @"burst scheduled a delivery per row");
	NSUInteger deliveredBeforeFinish = operation.rowDeliveriesCompleted;
	XCTAssertLessThanOrEqual(deliveredBeforeFinish, (NSUInteger)2);
	NSUInteger recordsBeforeFinish = viewer.recordedRecords.count;
	[operation finishRowProgressWithValue:700 success:YES];
	XCTAssertEqual(operation.lastDeliveredRowCount, (NSUInteger)700);
	XCTAssertEqual(viewer.recordedRecords.count, recordsBeforeFinish + 1,
				   @"terminal count was not delivered immediately");
	XCTAssertEqualObjects(viewer.recordedRecords.lastObject, @700);
	XCTAssertTrue([self history:viewer.label.displayHistory containsSubstring:@"700 report rows"]);
	[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
	XCTAssertEqualObjects(viewer.recordedRecords.lastObject, @700,
						  @"a stale scheduled delivery landed after the terminal count");
	XCTAssertEqualObjects(viewer.recordedRecords.lastObject, @700);
}

- (void)testViewerIgnoresCallbacksFromAnUnrelatedOperation {
	MADocument *document = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"stale-guard.mad"]]];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	viewer.labelStatus = label;

	MADOperation *stale = [[MADOperation alloc] init];
	[viewer operation:stale updateRecordsRead:321];
	XCTAssertFalse([self history:label.displayHistory containsSubstring:@"321"],
				   @"a stale operation's row count reached the label");
	[viewer operation:stale updatePages:9];
	XCTAssertEqual([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue], (NSUInteger)0,
				   @"a stale operation changed the viewer page count");
}

- (void)testViewerFirstUseMessagesAreLocalizedActionableAndFreeOfEngineJargon {
	NSString *missing = [MADViewerController refreshRequiredMessageForLoadState:0];
	NSString *legacy = [MADViewerController refreshRequiredMessageForLoadState:1];
	NSString *invalid = [MADViewerController refreshRequiredMessageForLoadState:3];
	for (NSString *message in @[missing ?: @"", legacy ?: @"", invalid ?: @""]) {
		XCTAssertGreaterThan(message.length, (NSUInteger)0);
		XCTAssertTrue([message.localizedLowercaseString containsString:@"refresh"]);
		XCTAssertFalse([message.localizedLowercaseString containsString:@"headless"]);
		XCTAssertFalse([message.localizedLowercaseString containsString:@"receipt"]);
		XCTAssertFalse([message.localizedLowercaseString containsString:@"e_generation"]);
	}
	XCTAssertNotEqualObjects(missing, legacy);
	XCTAssertNotEqualObjects(missing, invalid);
	NSString *preview = [MADViewerController staleQueryPreviewMessage];
	NSString *requiresRefresh = [MADViewerController staleQueryRequiresRefreshMessage];
	for (NSString *message in @[preview ?: @"", requiresRefresh ?: @""]) {
		XCTAssertGreaterThan(message.length, (NSUInteger)0);
		XCTAssertTrue([message.localizedLowercaseString containsString:@"refresh"]);
		XCTAssertFalse([message.localizedLowercaseString containsString:@"headless"]);
		XCTAssertFalse([message.localizedLowercaseString containsString:@"receipt"]);
	}
	XCTAssertTrue([preview.localizedLowercaseString containsString:@"design preview"]);
	XCTAssertNotEqualObjects(preview, requiresRefresh);
}

- (void)testViewerExportRefusesMissingResultBeforeTouchingPreviewFile {
	NSURL *previewURL = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
		URLByAppendingPathComponent:@"preview.pdf"];
	NSData *sentinel = [@"verified previous preview bytes" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:previewURL options:NSDataWritingAtomic error:NULL]);
	MADocument *document = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"export-guard.mad"]]];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	[viewer activity:nil];
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:previewURL], sentinel,
						  @"export without a result replaced or removed preview.pdf before refusal");
	[[NSFileManager defaultManager] removeItemAtURL:previewURL error:NULL];
}

#pragma mark - Viewer scrubber and progress lifecycle

- (MADPageSlider *)testPageSliderWithPages:(NSUInteger)pages
								  recorder:(MADScrubberRecorder *)recorder {
	UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 390.0, 844.0)];
	MADPageSlider *slider = [[MADPageSlider alloc] initWithFrame:CGRectZero];
	slider.sliderDelegate = recorder;
	[container addSubview:slider];
	slider.numberOfPages = pages;
	slider.enabled = YES;
	[container layoutIfNeeded];
	[slider setNeedsLayout];
	[slider layoutIfNeeded];
	return slider;
}

- (void)testPageSliderConversionsIndicatorAndProgrammaticSync {
	NSArray<NSNumber *> *counts = @[@0, @1, @2, @3, @10, @100, @1000, @9212,
									@200000, @331604, @1000000];
	for (NSNumber *number in counts) {
		NSUInteger pages = number.unsignedIntegerValue;
		MADScrubberRecorder *recorder = [[MADScrubberRecorder alloc] init];
		MADPageSlider *slider = [self testPageSliderWithPages:pages recorder:recorder];
		XCTAssertEqual(slider.numberOfPages, pages);
		if (pages == 0) {
			XCTAssertEqual(slider.currentPageIndex, NSNotFound);
			XCTAssertEqual([MADPageSlider pageIndexForSliderValue:0.0f numberOfPages:0], NSNotFound);
			XCTAssertTrue(slider.hidden);
			XCTAssertFalse(slider.isEnabled);
			XCTAssertFalse(slider.userInteractionEnabled);
			XCTAssertFalse(slider.slider.enabled);
		} else if (pages == 1) {
			XCTAssertEqual(slider.currentPageIndex, (NSUInteger)0);
			XCTAssertEqual([MADPageSlider pageIndexForSliderValue:57.0f numberOfPages:1], (NSUInteger)0);
			XCTAssertEqual([MADPageSlider sliderValueForPageIndex:0 numberOfPages:1], 0.0f);
			XCTAssertTrue(slider.hidden);
			XCTAssertFalse(slider.isEnabled);
			XCTAssertFalse(slider.userInteractionEnabled);
			XCTAssertFalse(slider.slider.enabled);
		} else {
			XCTAssertFalse(slider.hidden);
			XCTAssertTrue(slider.isEnabled);
			XCTAssertTrue(slider.userInteractionEnabled);
			XCTAssertTrue(slider.slider.enabled);
			XCTAssertEqual(slider.slider.minimumValue, 0.0f);
			XCTAssertEqual(slider.slider.maximumValue, (float)(pages - 1));
			NSArray<NSNumber *> *indices = @[@0, @(pages / 2), @(pages - 1)];
			for (NSNumber *indexNumber in indices) {
				NSUInteger index = indexNumber.unsignedIntegerValue;
				float value = [MADPageSlider sliderValueForPageIndex:index numberOfPages:pages];
				XCTAssertEqualWithAccuracy(value, (float)index, 0.0f);
				XCTAssertEqual([MADPageSlider pageIndexForSliderValue:value numberOfPages:pages], index);
				[slider setCurrentPageIndex:index animated:NO];
				XCTAssertEqual(slider.currentPageIndex, index);
				XCTAssertEqual(slider.value, value);
				XCTAssertEqual([MADPageSlider pageIndexForSliderValue:slider.slider.value numberOfPages:pages],
							   index);
			}
			XCTAssertEqual([MADPageSlider pageIndexForSliderValue:-99.0f numberOfPages:pages], (NSUInteger)0);
			XCTAssertEqual([MADPageSlider pageIndexForSliderValue:1e9f numberOfPages:pages], pages - 1);
			XCTAssertEqual([MADPageSlider pageIndexForSliderValue:NAN numberOfPages:pages], (NSUInteger)0);
			XCTAssertEqual([MADPageSlider pageIndexForSliderValue:1.4f numberOfPages:pages], (NSUInteger)1);
			if (pages > 2) {
				XCTAssertEqual([MADPageSlider pageIndexForSliderValue:1.5f numberOfPages:pages], (NSUInteger)2);
			} else {
				XCTAssertEqual([MADPageSlider pageIndexForSliderValue:1.5f numberOfPages:pages], (NSUInteger)1);
			}
			XCTAssertEqual(recorder.pages.count, (NSUInteger)0,
						   @"programmatic synchronization must not call the delegate");
		}
	}
	XCTAssertEqual([MADPageSlider sliderValueForPageIndex:999999 numberOfPages:1000000], 999999.0f);
	XCTAssertEqual([MADPageSlider pageIndexForSliderValue:999999.0f numberOfPages:1000000], (NSUInteger)999999);
	NSLocale *enUS = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	NSLocale *deDE = [NSLocale localeWithLocaleIdentifier:@"de_DE"];
	NSLocale *jaJP = [NSLocale localeWithLocaleIdentifier:@"ja_JP"];
	XCTAssertEqualObjects([MADPageSlider indicatorTextForPageIndex:0 numberOfPages:10 locale:enUS],
						  @"Page 1 of 10");
	XCTAssertEqualObjects([MADPageSlider indicatorTextForPageIndex:1233 numberOfPages:9212 locale:enUS],
						  @"Page 1,234 of 9,212");
	NSString *german = [MADPageSlider indicatorTextForPageIndex:1233 numberOfPages:9212 locale:deDE];
	XCTAssertTrue([german containsString:@"1.234"] && [german containsString:@"9.212"],
				  @"German grouping missing: %@", german);
	NSString *japanese = [MADPageSlider indicatorTextForPageIndex:1233 numberOfPages:9212 locale:jaJP];
	XCTAssertTrue([japanese containsString:@"1,234"] && [japanese containsString:@"9,212"],
				  @"Japanese grouping missing: %@", japanese);
	XCTAssertGreaterThan([MADPageSlider indicatorTextForPageIndex:0 numberOfPages:0 locale:enUS].length,
						 (NSUInteger)0);
}

- (void)testPageSliderScrubbingDeliversPacedLatestAndExactFinalPage {
	MADScrubberRecorder *recorder = [[MADScrubberRecorder alloc] init];
	MADPageSlider *slider = [self testPageSliderWithPages:10 recorder:recorder];
	MADSliderPageVertical *track = slider.slider;
	XCTAssertGreaterThan(track.trackRect.size.height, 0.0);
	XCTAssertFalse(slider.isScrubbing);
	XCTAssertFalse(slider.isPageIndicatorVisible);

	track.value = [MADPageSlider sliderValueForPageIndex:3 numberOfPages:10];
	[track sendActionsForControlEvents:UIControlEventValueChanged];
	XCTAssertTrue(slider.isPageIndicatorVisible);
	XCTAssertEqual(slider.currentPageIndex, (NSUInteger)3);
	[self runMainLoopFor:0.08];
	XCTAssertEqualObjects(recorder.pages.lastObject, @3);

	NSUInteger countBeforeBurst = recorder.pages.count;
	track.value = 5.0f;
	[track sendActionsForControlEvents:UIControlEventValueChanged];
	track.value = 6.0f;
	[track sendActionsForControlEvents:UIControlEventValueChanged];
	track.value = 7.0f;
	[track sendActionsForControlEvents:UIControlEventValueChanged];
	[self runMainLoopFor:0.08];
	XCTAssertEqualObjects(recorder.pages.lastObject, @7,
						  @"rapid scrubbing did not converge on the latest page");
	XCTAssertEqual(recorder.pages.count, countBeforeBurst + 1,
				   @"same-turn scrubbing events were not coalesced");

	track.value = 8.4f;
	[track sendActionsForControlEvents:UIControlEventTouchUpInside];
	XCTAssertEqual(track.value, 8.0f);
	XCTAssertEqual(slider.currentPageIndex, (NSUInteger)8);
	XCTAssertEqualObjects(recorder.pages.lastObject, @8);
	NSUInteger finalCount = recorder.pages.count;
	[self runMainLoopFor:0.08];
	XCTAssertEqual(recorder.pages.count, finalCount);
	XCTAssertEqualObjects(recorder.pages.lastObject, @8,
						  @"a stale queued delivery replaced the final page");

	track.value = 9.0f;
	[track sendActionsForControlEvents:UIControlEventTouchUpInside];
	XCTAssertEqualObjects(recorder.pages.lastObject, @9);

	track.value = 2.0f;
	[track sendActionsForControlEvents:UIControlEventTouchUpOutside];
	XCTAssertEqualObjects(recorder.pages.lastObject, @2);

	track.value = 4.0f;
	[track sendActionsForControlEvents:UIControlEventTouchCancel];
	XCTAssertEqualObjects(recorder.pages.lastObject, @4);
	XCTAssertFalse(slider.isScrubbing);
	[slider hidePageIndicatorAnimated:NO];
	XCTAssertFalse(slider.isPageIndicatorVisible);

	// VoiceOver adjustment moves one page and delivers it as a terminal change.
	[recorder.pages removeAllObjects];
	[slider setCurrentPageIndex:2 animated:NO];
	XCTAssertEqual(recorder.pages.count, (NSUInteger)0);
	[slider accessibilityIncrement];
	XCTAssertEqual(slider.currentPageIndex, (NSUInteger)3);
	XCTAssertEqualObjects(recorder.pages.lastObject, @3);
	XCTAssertTrue([slider.accessibilityValue containsString:@"4"],
				  @"accessibility value did not advance: %@", slider.accessibilityValue);
	[slider accessibilityDecrement];
	XCTAssertEqual(slider.currentPageIndex, (NSUInteger)2);
	XCTAssertEqualObjects(recorder.pages.lastObject, @2);

	// Shrinking the page count clamps the current position into the new range.
	[slider setCurrentPageIndex:9 animated:NO];
	slider.numberOfPages = 3;
	XCTAssertEqual(slider.currentPageIndex, (NSUInteger)2);
	XCTAssertEqual(track.maximumValue, 2.0f);
	XCTAssertEqual(track.value, 2.0f);
	slider.numberOfPages = 1;
	XCTAssertTrue(slider.hidden);
	XCTAssertFalse(slider.isEnabled);
	slider.numberOfPages = 0;
	XCTAssertEqual(slider.currentPageIndex, NSNotFound);

	// The transient indicator fades after interaction.
	slider.numberOfPages = 10;
	[slider setCurrentPageIndex:1 animated:NO];
	[slider accessibilityIncrement];
	XCTAssertTrue(slider.isPageIndicatorVisible);
	[self runMainLoopFor:1.9];
	XCTAssertFalse(slider.isPageIndicatorVisible, @"the page indicator did not fade after scrubbing");
}

- (void)testViewerPageNumberEntryParsing {
	XCTAssertEqual([MADViewerController pageNumberFromText:@"5"], (NSUInteger)5);
	XCTAssertEqual([MADViewerController pageNumberFromText:@" 1,234 "], (NSUInteger)1234);
	XCTAssertEqual([MADViewerController pageNumberFromText:@"1 234"], (NSUInteger)1234);
	XCTAssertEqual([MADViewerController pageNumberFromText:@"1000000"], (NSUInteger)1000000);
	XCTAssertEqual([MADViewerController pageNumberFromText:@"0"], (NSUInteger)0);
	XCTAssertEqual([MADViewerController pageNumberFromText:@"-1"], (NSUInteger)0);
	XCTAssertEqual([MADViewerController pageNumberFromText:@"12x"], (NSUInteger)0);
	XCTAssertEqual([MADViewerController pageNumberFromText:@"abc"], (NSUInteger)0);
	XCTAssertEqual([MADViewerController pageNumberFromText:@""], (NSUInteger)0);
	XCTAssertEqual([MADViewerController pageNumberFromText:@"9999999999999999999"], (NSUInteger)0);
	XCTAssertEqual([MADViewerController pageNumberFromText:nil], (NSUInteger)0);
}

- (void)testViewerTerminalProgressSurvivesCompletionAndRejectsDelayedCallbacks {
	MADProgressProgressDocument *document = [[MADProgressProgressDocument alloc]
		initWithFileURL:[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"progress-ops.mad"]]];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	viewer.labelStatus = label;

	MADOperationRefreshReload *operationA = [[MADOperationRefreshReload alloc] initWithDocument:document
																				viewController:viewer
																			databaseConnection:nil];
	MADOperationRefreshReload *operationB = [[MADOperationRefreshReload alloc] initWithDocument:document
																				viewController:viewer
																			databaseConnection:nil];
	MADOperationRefreshReload *operationC = [[MADOperationRefreshReload alloc] initWithDocument:document
																				viewController:viewer
																			databaseConnection:nil];
	viewer.activeRefreshOperation = operationA;
	[viewer operation:operationA updateRecordsRead:10];
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"10"]);

	// Replacement A -> B: a delayed callback from A is rejected.
	viewer.activeRefreshOperation = operationB;
	[viewer operation:operationA updateRecordsRead:999];
	XCTAssertFalse([self history:label.displayHistory containsSubstring:@"999"]);
	[viewer operation:operationB updateRecordsRead:20];
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"20"]);

	// Completing B clears the active operation; B's queued terminal delivery is
	// still accepted, while a newer C rejects B afterwards.
	[viewer operationDidFinish:operationB errors:@[]];
	XCTAssertNil(viewer.activeRefreshOperation);
	XCTAssertEqual(viewer.lastFinishedRefreshOperation, operationB);
	[label clearErrorStatus];
	[label.displayHistory removeAllObjects];
	[viewer operation:operationB updateRecordsRead:700];
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"700"],
				  @"queued terminal row count was dropped after completion");
	[viewer operation:operationB updatePages:9];
	XCTAssertTrue([self history:label.displayHistory containsSubstring:@"9"],
				  @"queued page update was dropped after completion");
	viewer.activeRefreshOperation = operationC;
	[label.displayHistory removeAllObjects];
	[viewer operation:operationB updateRecordsRead:888];
	XCTAssertEqual(label.displayHistory.count, (NSUInteger)0,
				   @"a superseded operation's delayed callback reached the label");
	[viewer cancelActiveRefresh];
}

- (void)testOperationRefreshReloadNilDatabaseNotificationsAreIgnored {
	MADProgressProgressDocument *document = [[MADProgressProgressDocument alloc]
		initWithFileURL:[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"nil-db-progress.mad"]]];
	document.progressDatabase = nil;
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADOperationRefreshReload *operation = [[MADOperationRefreshReload alloc] initWithDocument:document
																				viewController:viewer
																			databaseConnection:nil];
	NSDictionary *info = @{ MADDatabaseNumberOfRowsReadKey: @(42) };
	[operation reportDocumentDidReadRows:[NSNotification notificationWithName:MADNotificationDidReadRowsName
																		 object:nil userInfo:info]];
	[operation reportDocumentDidReadRows:[NSNotification notificationWithName:MADNotificationDidReadRowsName
																		 object:[[NSObject alloc] init] userInfo:info]];
	XCTAssertEqual(operation.rowsReceivedCount, (NSUInteger)0,
				   @"a notification without the document's database was accepted");
	XCTAssertEqual(viewer.recordedRecords.count, (NSUInteger)0);
}

- (void)testOperationRefreshReloadConcurrentFinalizationDeliversTerminalOnce {
	MADProgressProgressDocument *document = [[MADProgressProgressDocument alloc]
		initWithFileURL:[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"concurrent-finish.mad"]]];
	document.progressDatabase = [[NSObject alloc] init];
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADOperationRefreshReload *operation = [[MADOperationRefreshReload alloc] initWithDocument:document
																				viewController:viewer
																			databaseConnection:nil];
	dispatch_group_t group = dispatch_group_create();
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	for (NSUInteger i = 0; i < 32; i++) {
		dispatch_group_async(group, queue, ^{
			[operation finishRowProgressWithValue:55 success:YES];
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
	while (viewer.recordedRecords.count == 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
	[self runMainLoopFor:0.1];
	XCTAssertEqual(operation.lastDeliveredRowCount, (NSUInteger)55);
	XCTAssertEqual(viewer.recordedRecords.count, (NSUInteger)1,
				   @"concurrent terminal reports delivered more than once: %@", viewer.recordedRecords);
	XCTAssertEqualObjects(viewer.recordedRecords.firstObject, @55);
}

#pragma mark - Live Employees workflow (private staged fixture)

static NSString *MADLiveProxyCommand(uint16_t port, NSString *command) {
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	if (fd < 0) return nil;
	struct sockaddr_in address;
	memset(&address, 0, sizeof(address));
	address.sin_family = AF_INET;
	address.sin_port = htons(port);
	address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0) {
		close(fd);
		return nil;
	}
	NSData *payload = [[command stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
	(void)write(fd, payload.bytes, payload.length);
	char buffer[64] = {0};
	ssize_t n = read(fd, buffer, sizeof(buffer) - 1);
	close(fd);
	return n > 0 ? [[NSString alloc] initWithBytes:buffer length:(NSUInteger)n encoding:NSUTF8StringEncoding] : nil;
}

static NSString *MADLiveColumnKeyEnding(NSArray<NSString *> *keys, NSString *field) {
	for (NSString *key in keys) {
		NSString *unquoted = [[key stringByReplacingOccurrencesOfString:@"\"" withString:@""]
			stringByReplacingOccurrencesOfString:@"`" withString:@""];
		if ([unquoted isEqualToString:field] ||
			[unquoted hasSuffix:[@"." stringByAppendingString:field]]) {
			return key;
		}
	}
	return nil;
}

- (NSURL *)liveWorkflowDirectory {
	NSURL *documents = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
	return [documents URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
}

- (nullable NSDictionary *)liveWorkflowConfig {
	return [NSDictionary dictionaryWithContentsOfURL:
		[[self liveWorkflowDirectory] URLByAppendingPathComponent:@"config.plist"]];
}

- (NSString *)liveRowRowValue:(id)value {
	if (value == nil || [value isKindOfClass:[NSNull class]]) return @"\\N";
	return [value description];
}

- (BOOL)liveSaveCredentialsForDocument:(MADocument *)document config:(NSDictionary *)config {
	MADDatabaseConnection *connection = document.database.databaseConnection;
	if (connection == nil) return NO;
	return [MADKeyChain saveUsername:config[@"username"] ?: @""
						 andPassword:config[@"password"] ?: @""
							  forKey:connection.connectionString] == errSecSuccess;
}

- (void)liveRemoveCredentialsForDocument:(MADocument *)document {
	MADDatabaseConnection *connection = document.database.databaseConnection;
	if (connection == nil) return;
	NSError *error = nil;
	(void)[MADKeyChain deleteSavedPasswordForKey:connection.connectionString error:&error];
}

- (BOOL)liveOpenDocument:(MADocument *)document {
	__block BOOL done = NO;
	__block BOOL success = NO;
	[document openWithCompletionHandler:^(BOOL didOpen) { success = didOpen; done = YES; }];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20.0];
	while (!done && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
	return success;
}

- (void)liveCloseDocument:(MADocument *)document {
	__block BOOL done = NO;
	[document closeWithCompletionHandler:^(BOOL __unused success) { done = YES; }];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20.0];
	while (!done && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
}

/// Runs one real UIKit viewer refresh: the same MADOperationRefreshReload the
/// Refresh button creates, with the real MADViewerController observing it.
- (nullable MADOperationRefreshReload *)liveRefreshDocument:(MADocument *)document
													 viewer:(MADViewerController *)viewer
													timeout:(NSTimeInterval)timeout
												 errorsOut:(NSArray<NSError *> **)outErrors {
	MADOperationRefreshReload *refresh = [[MADOperationRefreshReload alloc]
		initWithDocument:document
		  viewController:(id)viewer
	  databaseConnection:document.database.databaseConnection];
	[refresh addObserver:viewer];
	[viewer setValue:refresh forKey:@"activeRefreshOperation"];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation:refresh];
	[self waitForOperation:refresh timeout:timeout];
	[self runMainLoopFor:0.5];
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	if (refresh != nil) {
		MADAggregateDiagnosticCounters workerCounters = [refresh diagnosticCounters];
		MADAggregateDiagnosticsMergeCounters(MADAggregateDiagnosticCurrentContext(), &workerCounters);
	}
#endif
	if (outErrors) *outErrors = refresh.errors ?: @[];
	(void)queue;
	return refresh;
}

- (nullable NSString *)liveDigestForResult:(MADDataResult *)result
						 expectedKeysOut:(NSArray<NSString *> * _Nullable * _Nullable)keysOut
						  groupDigestOut:(NSString * _Nullable * _Nullable)groupDigestOut
						  distinctGroups:(NSUInteger * _Nullable)distinctGroupsOut {
	if (result == nil) return nil;
	NSArray<NSString *> *columns = result.columnKeys ?: @[];
	NSString *deptKey = MADLiveColumnKeyEnding(columns, @"dept_name");
	NSString *lastKey = MADLiveColumnKeyEnding(columns, @"last_name");
	NSString *firstKey = MADLiveColumnKeyEnding(columns, @"first_name");
	if (deptKey == nil || lastKey == nil || firstKey == nil) return nil;
	if (keysOut) *keysOut = @[deptKey, lastKey, firstKey];
	NSMutableArray<NSString *> *rows = [NSMutableArray arrayWithCapacity:result.numberOfRows];
	NSMutableDictionary<NSString *, NSNumber *> *groupCounts = [NSMutableDictionary dictionary];
	MADDataTableFast *table = result.dataTable;
	for (NSUInteger index = 0; index < result.numberOfRows; index++) {
		NSUInteger rowID = index + 1;
		NSError *rowError = nil;
		NSDictionary *deptRow = [table dataForRow:rowID column:deptKey error:&rowError];
		if (deptRow == nil || rowError != nil) return nil;
		NSDictionary *lastRow = [table dataForRow:rowID column:lastKey error:&rowError];
		if (lastRow == nil || rowError != nil) return nil;
		NSDictionary *firstRow = [table dataForRow:rowID column:firstKey error:&rowError];
		if (firstRow == nil || rowError != nil) return nil;
		NSString *dept = [self liveRowRowValue:deptRow[deptKey]];
		NSString *last = [self liveRowRowValue:lastRow[lastKey]];
		NSString *first = [self liveRowRowValue:firstRow[firstKey]];
		[rows addObject:[NSString stringWithFormat:@"%@\x1f%@\x1f%@", dept, last, first]];
		NSNumber *old = groupCounts[dept] ?: @0;
		groupCounts[dept] = @(old.unsignedIntegerValue + 1);
	}
	[rows sortUsingSelector:@selector(compare:)];
	NSMutableString *canonical = [NSMutableString string];
	for (NSString *row in rows) {
		[canonical appendString:row];
		[canonical appendString:@"\x1e"];
	}
	NSData *rowData = [canonical dataUsingEncoding:NSUTF8StringEncoding];
	NSString *rowDigest = MADPublicationSHA256HexForData(rowData);
	if (groupDigestOut || distinctGroupsOut) {
		NSArray<NSString *> *groups = [groupCounts.allKeys sortedArrayUsingSelector:@selector(compare:)];
		NSMutableString *groupCanonical = [NSMutableString string];
		for (NSString *group in groups) {
			[groupCanonical appendFormat:@"%@\x1f%lu\x1e", group, (unsigned long)groupCounts[group].unsignedIntegerValue];
		}
		if (groupDigestOut) {
			*groupDigestOut = MADPublicationSHA256HexForData([groupCanonical dataUsingEncoding:NSUTF8StringEncoding]);
		}
		if (distinctGroupsOut) *distinctGroupsOut = groups.count;
	}
	return rowDigest;
}

- (BOOL)liveImageHasInk:(nullable UIImage *)image {
	if (image == nil || image.CGImage == nil) return NO;
	CGImageRef cg = image.CGImage;
	size_t width = CGImageGetWidth(cg);
	size_t height = CGImageGetHeight(cg);
	if (width == 0 || height == 0) return NO;
	NSMutableData *pixels = [NSMutableData dataWithLength:width * height * 4];
	CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
	CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width * 4,
		space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
	CGColorSpaceRelease(space);
	if (context == NULL) return NO;
	CGContextDrawImage(context, CGRectMake(0, 0, width, height), cg);
	CGContextRelease(context);
	const uint8_t *bytes = pixels.bytes;
	NSUInteger nonWhite = 0;
	for (size_t i = 0; i < width * height; i++) {
		uint8_t r = bytes[i * 4], g = bytes[i * 4 + 1], b = bytes[i * 4 + 2], a = bytes[i * 4 + 3];
		if (a > 16 && (r < 245 || g < 245 || b < 245)) nonWhite++;
	}
	return nonWhite > 25;
}

- (nullable UIImage *)liveRenderPage:(NSUInteger)pageIndex
							 document:(MADocument *)document
							   viewer:(MADViewerController *)viewer
							 errorOut:(NSError **)outError {
	NSUInteger total = document.numberOfPages;
	MADPageViewAttributes *attributes = [[MADPageViewAttributes alloc]
		initWithCurrentPage:pageIndex + 1 total:MAX(total, pageIndex + 1) size:document.paperSize];
	MADDocumentPageController *pageController = [MADDocumentPageController
		newDocumentPageController:document pageAttributes:attributes];
	pageController.delegate = (id)viewer;
	[pageController loadViewIfNeeded];
	UIView *documentView = pageController.documentView;
	if (documentView == nil) return nil;
	UIGraphicsBeginImageContextWithOptions(documentView.bounds.size, YES, 1.0);
	CGContextRef context = UIGraphicsGetCurrentContext();
	[[UIColor whiteColor] setFill];
	CGContextFillRect(context, documentView.bounds);
	[(MADReportPageView *)documentView drawRect:documentView.bounds];
	UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	MADReportPageView *pageView = (MADReportPageView *)documentView;
	if (pageView.renderError != nil) {
		if (outError) *outError = pageView.renderError;
		return nil;
	}
	return image;
}

- (void)testLiveEmployeesPhaseARefreshBrowseEditSave {
	NSDictionary *config = [self liveWorkflowConfig];
	if (config == nil) {
		XCTSkip(@"Stage the private live fixture/config in the app Documents MADUX3LiveEmployees directory.");
	}
	NSURL *directory = [self liveWorkflowDirectory];
	NSURL *madURL = [directory URLByAppendingPathComponent:config[@"filename"] ?: @"Employees.mad"];
	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"open failed: %@", error);
	XCTAssertFalse(document.resultVerified);
	XCTAssertTrue([self liveSaveCredentialsForDocument:document config:config], @"could not seed isolated simulator credentials");

	// First-use state: opening the viewer must not start a network refresh.
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	[viewer viewDidAppear:NO];
	[self runMainLoopFor:0.2];
	XCTAssertNotNil(viewer.labelStatus);

	// Compare the compiled query's materialized rows against the independent
	// native SQL multiset, and group counts against the native grouping.
	NSArray<NSError *> *errors = nil;
	MADOperationRefreshReload *first = [self liveRefreshDocument:document viewer:viewer timeout:240.0 errorsOut:&errors];
	XCTAssertTrue(first.isFinished, @"first refresh did not finish");
	XCTAssertTrue(first.completedSuccessfully, @"successful refresh did not report completion");
	XCTAssertEqual(errors.count, (NSUInteger)0, @"first refresh failed: %@", errors.firstObject);
	NSLog(@"LIVE first refresh: verified=%d stale=%d loadState=%ld hasChanges=%d queryRev=%lu",
		  document.resultVerified ? 1 : 0, document.isCurrentResultStaleForQueryChange ? 1 : 0,
		  (long)document.publicationLoadState, document.storeContext.hasChanges ? 1 : 0,
		  (unsigned long)document.storeContext.queryChangeRevision);
	XCTAssertTrue(document.resultVerified, @"first refresh result not verified");
	MADDataResult *firstResult = document.currentResult;
	XCTAssertNotNil(firstResult);
	NSString *groupDigest = nil;
	NSUInteger distinctGroups = 0;
	NSString *rowDigest = [self liveDigestForResult:firstResult expectedKeysOut:nil groupDigestOut:&groupDigest distinctGroups:&distinctGroups];
	XCTAssertEqual(firstResult.numberOfRows, [config[@"expectedRowCount"] unsignedIntegerValue]);
	XCTAssertEqualObjects(rowDigest, config[@"expectedMultisetSha256"], @"materialized rows differ from native SQL multiset (keys=%@)", firstResult.columnKeys);
	XCTAssertEqual(distinctGroups, [config[@"expectedDistinctGroups"] unsignedIntegerValue]);
	XCTAssertEqualObjects(groupDigest, config[@"expectedGroupCountsSha256"], @"group counts differ from native SQL");
	NSString *firstGeneration = firstResult.identifier;
	NSDate *firstDate = [document publishedAtForResult:firstResult];
	XCTAssertNotNil(firstDate);
	NSUInteger pageCount = document.numberOfPages;
	XCTAssertGreaterThan(pageCount, (NSUInteger)0, @"report formatted no pages");
	XCTAssertEqual([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue], pageCount);

	// Browse first, middle, near group boundaries and last pages; each page draws
	// without a render error and the sampled pages are saved privately.
	NSArray<NSNumber *> *samplePages = @[@0, @(pageCount / 2), @(pageCount - 1)];
	NSMutableArray<NSNumber *> *orderedSamples = [samplePages mutableCopy];
	NSArray<NSNumber *> *fractions = @[@0.12, @0.28, @0.46, @0.63, @0.8];
	for (NSNumber *fraction in fractions) {
		NSUInteger sample = (NSUInteger)(fraction.doubleValue * (double)pageCount);
		if (sample < pageCount) [orderedSamples addObject:@(sample)];
	}
	NSMutableArray<NSString *> *savedScreens = [NSMutableArray array];
	NSUInteger screenIndex = 0;
	for (NSNumber *sample in orderedSamples) {
		NSUInteger pageIndex = MIN(sample.unsignedIntegerValue, pageCount > 0 ? pageCount - 1 : 0);
		NSError *pageError = nil;
		UIImage *image = [self liveRenderPage:pageIndex document:document viewer:viewer errorOut:&pageError];
		XCTAssertNotNil(image, @"page %lu failed to render: %@", (unsigned long)pageIndex, pageError);
		XCTAssertTrue([self liveImageHasInk:image], @"page %lu rendered blank", (unsigned long)pageIndex);
		NSString *name = [NSString stringWithFormat:@"phaseA-first-refresh-page-%lu.png", (unsigned long)pageIndex];
		if (image != nil) {
			XCTAssertTrue([UIImagePNGRepresentation(image) writeToURL:[directory URLByAppendingPathComponent:name] atomically:YES]);
			[savedScreens addObject:name];
		}
		screenIndex++;
	}

	// Refresh a second time: a new generation replaces the result only on success.
	errors = nil;
	MADOperationRefreshReload *second = [self liveRefreshDocument:document viewer:viewer timeout:240.0 errorsOut:&errors];
	XCTAssertTrue(second.isFinished);
	XCTAssertTrue(second.completedSuccessfully, @"successful second refresh did not report completion");
	XCTAssertEqual(errors.count, (NSUInteger)0, @"second refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	XCTAssertNotEqualObjects(document.currentResult.identifier, firstGeneration);
	XCTAssertEqual(document.currentResult.numberOfRows, [config[@"expectedRowCount"] unsignedIntegerValue]);
	NSDate *secondDate = [document publishedAtForResult:document.currentResult];
	XCTAssertNotNil(secondDate);
	XCTAssertGreaterThanOrEqual(secondDate.timeIntervalSince1970, firstDate.timeIntervalSince1970);
	NSUInteger secondPageCount = document.numberOfPages;
	XCTAssertGreaterThan(secondPageCount, (NSUInteger)0);

	// Edit a label style (layout edit, query unchanged): the verified rows are
	// reused and the save restamps the definition digest while keeping the time.
	NSArray *elements = [document.storeContext objectsForEntity:@"RptqDocumentElement"];
	RptqObject *editedElement = [[elements sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
		long long left = [[a valueForKey:@"identifier"] longLongValue];
		long long right = [[b valueForKey:@"identifier"] longLongValue];
		return left < right ? NSOrderedAscending : (left > right ? NSOrderedDescending : NSOrderedSame);
	}] firstObject];
	XCTAssertNotNil(editedElement);
	double oldSize = [[editedElement valueForKey:@"fontsize"] doubleValue];
	double newSize = oldSize > 0 ? oldSize + 1.0 : 12.0;
	[editedElement setValue:@(newSize) forKey:@"fontsize"];
	XCTAssertTrue(document.storeContext.hasChanges);
	XCTAssertFalse(document.isCurrentResultStaleForQueryChange);
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"layout edit refused export: %@", exportError);
	NSString *generationBeforeSave = document.currentResult.identifier;
	NSDate *dateBeforeSave = [document publishedAtForResult:document.currentResult];
	__block BOOL saved = NO;
	[document saveToURL:madURL forSaveOperation:UIDocumentSaveForOverwriting completionHandler:^(BOOL success) { saved = success; }];
	XCTAssertTrue(saved, @"same-path save after refresh failed");
	XCTAssertTrue(document.resultVerified, @"save invalidated the verified result");
	XCTAssertEqualObjects(document.currentResult.identifier, generationBeforeSave);
	XCTAssertEqualObjects([document publishedAtForResult:document.currentResult], dateBeforeSave);
	NSDictionary *manifest = nil;
	XCTAssertEqual(MADPublicationReadReceiptWithParameters(document, nil, &manifest, &error), MADPublicationReceiptStateValid, @"%@", error);
	XCTAssertEqualObjects(manifest[@"generation"], generationBeforeSave);

	NSDictionary *state = @{
		@"generation": generationBeforeSave,
		@"publishedAt": @(dateBeforeSave.timeIntervalSince1970),
		@"rowCount": @(document.currentResult.numberOfRows),
		@"pageCount": @(secondPageCount),
		@"editedElementIdentifier": [editedElement valueForKey:@"identifier"] ?: @0,
		@"editedFontSize": @(newSize),
		@"screens": savedScreens,
	};
	XCTAssertTrue([state writeToURL:[directory URLByAppendingPathComponent:@"phaseA-state.plist"] atomically:YES]);
	[self liveRemoveCredentialsForDocument:document];
	[self liveCloseDocument:document];
}

- (void)testLiveEmployeesPhaseBReopenOfflineFreshProcess {
	NSDictionary *config = [self liveWorkflowConfig];
	NSURL *directory = [self liveWorkflowDirectory];
	NSDictionary *state = [NSDictionary dictionaryWithContentsOfURL:[directory URLByAppendingPathComponent:@"phaseA-state.plist"]];
	if (config == nil || state == nil) {
		XCTSkip(@"Run phase A first to create the saved fixture state.");
	}
	NSURL *madURL = [directory URLByAppendingPathComponent:config[@"filename"] ?: @"Employees.mad"];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	NSError *error = nil;
	XCTAssertTrue([self liveOpenDocument:document], @"offline open failed: %@", error);
	// A fresh process must load the verified generation alone; the phase A test
	// removed the saved credentials so any source read would prompt or fail.
	XCTAssertEqual(document.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertNil(document.publicationLoadError);
	XCTAssertTrue(document.resultVerified);
	XCTAssertNotNil(document.currentResult);
	XCTAssertEqualObjects(document.currentResult.identifier, state[@"generation"]);
	XCTAssertEqual(document.currentResult.numberOfRows, [state[@"rowCount"] unsignedIntegerValue]);
	NSDate *published = [document publishedAtForResult:document.currentResult];
	XCTAssertNotNil(published);
	XCTAssertEqualWithAccuracy(published.timeIntervalSince1970, [state[@"publishedAt"] doubleValue], 1.0);
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"offline result refused export: %@", exportError);
	RptqObject *element = [document.storeContext objectForEntity:@"RptqDocumentElement"
													 identifier:[state[@"editedElementIdentifier"] longLongValue]];
	XCTAssertNotNil(element);
	XCTAssertEqualWithAccuracy([[element valueForKey:@"fontsize"] doubleValue],
							   [state[@"editedFontSize"] doubleValue], 0.001,
							   @"layout edit was not persisted to the saved document");

	// Display the retained result in the real UIKit viewer with no source access.
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	[viewer viewDidAppear:NO];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:180.0];
	while ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0 &&
		   deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
	}
	[self runMainLoopFor:0.5];
	NSUInteger pageCount = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
	XCTAssertEqual(pageCount, [state[@"pageCount"] unsignedIntegerValue], @"offline reopen page count changed");
	XCTAssertNotNil(viewer.labelStatus);
	XCTAssertFalse(viewer.labelStatus.isDisplayingErrorStatus,
				   @"offline reopen showed an error status: %@", viewer.labelStatus.attributedText.string);

	NSUInteger samplePages[3] = {0, pageCount / 2, pageCount > 0 ? pageCount - 1 : 0};
	for (NSUInteger i = 0; i < 3; i++) {
		NSUInteger pageIndex = samplePages[i];
		NSError *pageError = nil;
		UIImage *image = [self liveRenderPage:pageIndex document:document viewer:viewer errorOut:&pageError];
		XCTAssertNotNil(image, @"offline page %lu failed: %@", (unsigned long)pageIndex, pageError);
		XCTAssertTrue([self liveImageHasInk:image], @"offline page %lu rendered blank", (unsigned long)pageIndex);
		if (image != nil) {
			NSString *name = [NSString stringWithFormat:@"phaseB-offline-page-%lu.png", (unsigned long)pageIndex];
			XCTAssertTrue([UIImagePNGRepresentation(image) writeToURL:[directory URLByAppendingPathComponent:name] atomically:YES]);
		}
	}
	[self liveCloseDocument:document];
}

- (void)testLiveEmployeesPhaseCFailureRetainedAndRetry {
	NSDictionary *config = [self liveWorkflowConfig];
	NSURL *directory = [self liveWorkflowDirectory];
	NSDictionary *state = [NSDictionary dictionaryWithContentsOfURL:[directory URLByAppendingPathComponent:@"phaseA-state.plist"]];
	if (config == nil || state == nil) {
		XCTSkip(@"Run phase A first to create the saved fixture state.");
	}
	NSURL *madURL = [directory URLByAppendingPathComponent:config[@"filename"] ?: @"Employees.mad"];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	NSError *error = nil;
	XCTAssertTrue([self liveOpenDocument:document], @"open failed: %@", error);
	XCTAssertTrue(document.resultVerified);
	XCTAssertTrue([self liveSaveCredentialsForDocument:document config:config], @"could not seed simulator credentials");
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	[viewer viewDidAppear:NO];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:120.0];
	while ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0 &&
		   deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
	}
	[self runMainLoopFor:0.3];
	NSString *baselineGeneration = document.currentResult.identifier;
	NSDate *baselineDate = [document publishedAtForResult:document.currentResult];
	NSUInteger baselineRows = document.currentResult.numberOfRows;
	NSUInteger baselinePages = document.numberOfPages;
	XCTAssertGreaterThan(baselinePages, (NSUInteger)0);

	// Isolated endpoint loss: the disposable proxy refuses connections.
	NSString *downReply = MADLiveProxyCommand([config[@"controlPort"] unsignedShortValue], @"down");
	XCTAssertTrue([downReply containsString:@"ok"], @"proxy down command failed: %@", downReply);
	NSArray<NSError *> *errors = nil;
	MADOperationRefreshReload *failed = [self liveRefreshDocument:document viewer:viewer timeout:120.0 errorsOut:&errors];
	XCTAssertTrue(failed.isFinished);
	XCTAssertFalse(failed.completedSuccessfully, @"failed refresh reported completion");
	XCTAssertGreaterThan(errors.count, (NSUInteger)0, @"refresh succeeded with the source endpoint down");
	XCTAssertEqual(document.currentResult.identifier, baselineGeneration, @"failed refresh replaced the retained result");
	XCTAssertEqual(document.currentResult.numberOfRows, baselineRows);
	XCTAssertEqualObjects([document publishedAtForResult:document.currentResult], baselineDate);
	XCTAssertTrue(document.resultVerified, @"failed refresh invalidated the previous verified result");
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"failed refresh made prior result unexportable: %@", exportError);
	XCTAssertNotNil(viewer.labelStatus);
	XCTAssertTrue(viewer.labelStatus.isDisplayingErrorStatus);

	// Browse the retained result while the source is down.
	NSError *pageError = nil;
	NSUInteger retainedPage = baselinePages / 2;
	UIImage *retainedImage = [self liveRenderPage:retainedPage document:document viewer:viewer errorOut:&pageError];
	XCTAssertNotNil(retainedImage, @"retained page failed: %@", pageError);
	XCTAssertTrue([self liveImageHasInk:retainedImage], @"retained page rendered blank");
	if (retainedImage != nil) {
		XCTAssertTrue([UIImagePNGRepresentation(retainedImage) writeToURL:
			[directory URLByAppendingPathComponent:@"phaseC-retained-page.png"] atomically:YES]);
	}

	// Reconnect the isolated endpoint and retry; success replaces the result.
	NSString *upReply = MADLiveProxyCommand([config[@"controlPort"] unsignedShortValue], @"up");
	XCTAssertTrue([upReply containsString:@"ok"], @"proxy up command failed: %@", upReply);
	errors = nil;
	MADOperationRefreshReload *retry = [self liveRefreshDocument:document viewer:viewer timeout:240.0 errorsOut:&errors];
	XCTAssertTrue(retry.isFinished);
	XCTAssertTrue(retry.completedSuccessfully, @"successful retry did not report completion");
	XCTAssertEqual(errors.count, (NSUInteger)0, @"retry refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	XCTAssertNotEqualObjects(document.currentResult.identifier, baselineGeneration,
							 @"retry did not publish a new generation");
	XCTAssertEqual(document.currentResult.numberOfRows, [config[@"expectedRowCount"] unsignedIntegerValue]);
	NSDate *retryDate = [document publishedAtForResult:document.currentResult];
	XCTAssertNotNil(retryDate);
	XCTAssertGreaterThanOrEqual(retryDate.timeIntervalSince1970, baselineDate.timeIntervalSince1970);
	NSUInteger retryPages = document.numberOfPages;
	XCTAssertGreaterThan(retryPages, (NSUInteger)0);
	pageError = nil;
	UIImage *retryImage = [self liveRenderPage:MIN(retainedPage, retryPages - 1) document:document viewer:viewer errorOut:&pageError];
	XCTAssertNotNil(retryImage, @"retried page failed: %@", pageError);
	XCTAssertTrue([self liveImageHasInk:retryImage], @"retried page rendered blank");
	if (retryImage != nil) {
		XCTAssertTrue([UIImagePNGRepresentation(retryImage) writeToURL:
			[directory URLByAppendingPathComponent:@"phaseC-retried-page.png"] atomically:YES]);
	}
	NSDictionary *finalState = @{
		@"retryGeneration": document.currentResult.identifier ?: @"",
		@"retryPublishedAt": @(retryDate.timeIntervalSince1970),
		@"retryRows": @(document.currentResult.numberOfRows),
		@"retryPages": @(retryPages),
	};
	XCTAssertTrue([finalState writeToURL:[directory URLByAppendingPathComponent:@"phaseC-state.plist"] atomically:YES]);
	[self liveRemoveCredentialsForDocument:document];
	[self liveCloseDocument:document];
}

#pragma mark - Paging and resource characterization

static double MADLiveUptimeMs(void) {
	return [NSProcessInfo processInfo].systemUptime * 1000.0;
}

static double MADLiveProcessAgeMs(void) {
	int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
	struct kinfo_proc info;
	size_t size = sizeof(info);
	memset(&info, 0, sizeof(info));
	if (sysctl(mib, 4, &info, &size, NULL, 0) != 0 || size == 0) return -1.0;
	struct timeval now;
	gettimeofday(&now, NULL);
	double start = (double)info.kp_proc.p_starttime.tv_sec + (double)info.kp_proc.p_starttime.tv_usec / 1000000.0;
	double current = (double)now.tv_sec + (double)now.tv_usec / 1000000.0;
	return MAX(0.0, (current - start) * 1000.0);
}

static double MADLivePhysFootprintMB(void) {
	struct task_vm_info info;
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) {
		return 0.0;
	}
	return (double)info.phys_footprint / (1024.0 * 1024.0);
}

static double MADLiveProcessCPUSeconds(void) {
	struct timespec ts;
	if (clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &ts) != 0) return -1.0;
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

static double MADLiveThreadCPUSeconds(void) {
	struct timespec ts;
	if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) != 0) return -1.0;
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

static double MADLiveMegabytes(uint64_t bytes) {
	return (double)bytes / (1024.0 * 1024.0);
}

static NSDictionary *MADLiveMemorySnapshot(void) {
	struct task_vm_info info;
	memset(&info, 0, sizeof(info));
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
	malloc_statistics_t mallocStats;
	memset(&mallocStats, 0, sizeof(mallocStats));
	malloc_zone_statistics(malloc_default_zone(), &mallocStats);
	NSMutableDictionary *snapshot = [@{
		@"vmInfoSuccess": @(kr == KERN_SUCCESS),
		@"vmInfoCount": @(count),
		@"residentMB": @(MADLiveMegabytes(info.resident_size)),
		@"residentPeakMB": @(MADLiveMegabytes(info.resident_size_peak)),
		@"dirtyInternalMB": @(MADLiveMegabytes(info.internal)),
		@"dirtyInternalPeakMB": @(MADLiveMegabytes(info.internal_peak)),
		@"externalMB": @(MADLiveMegabytes(info.external)),
		@"externalPeakMB": @(MADLiveMegabytes(info.external_peak)),
		@"reusableMB": @(MADLiveMegabytes(info.reusable)),
		@"reusablePeakMB": @(MADLiveMegabytes(info.reusable_peak)),
		@"compressedMB": @(MADLiveMegabytes(info.compressed)),
		@"compressedPeakMB": @(MADLiveMegabytes(info.compressed_peak)),
		@"compressedLifetimeMB": @(MADLiveMegabytes(info.compressed_lifetime)),
		@"physFootprintMB": @(MADLiveMegabytes(info.phys_footprint)),
		@"ledgerPhysFootprintPeakMB": @(MADLiveMegabytes((uint64_t)MAX(info.ledger_phys_footprint_peak, (int64_t)0))),
		@"mallocLiveMB": @(MADLiveMegabytes(mallocStats.size_in_use)),
		@"mallocAllocatedMB": @(MADLiveMegabytes(mallocStats.size_allocated)),
		@"mallocMaxLiveMB": @(MADLiveMegabytes(mallocStats.max_size_in_use)),
		@"mallocBlocksInUse": @(mallocStats.blocks_in_use),
		@"processCPUSeconds": @(MADLiveProcessCPUSeconds()),
		@"mainThreadCPUSeconds": @(MADLiveThreadCPUSeconds()),
		@"processAgeMs": @(MADLiveProcessAgeMs()),
	} mutableCopy];
	return [snapshot copy];
}

static NSDictionary *MADLiveLatencyStats(NSArray<NSNumber *> *samplesMs) {
	NSArray<NSNumber *> *sorted = [samplesMs sortedArrayUsingSelector:@selector(compare:)];
	NSUInteger count = sorted.count;
	if (count == 0) return @{ @"count": @0 };
	double p50 = sorted[(NSUInteger)((count - 1) * 50 / 100)].doubleValue;
	double p95 = sorted[(NSUInteger)((count - 1) * 95 / 100)].doubleValue;
	double worst = sorted.lastObject.doubleValue;
	double sum = 0;
	for (NSNumber *value in sorted) sum += value.doubleValue;
	return @{
		@"count": @(count),
		@"p50Ms": @(p50),
		@"p95Ms": @(p95),
		@"worstMs": @(worst),
		@"meanMs": @(sum / (double)count),
	};
}

static unsigned long long MADLiveDirectoryBytes(NSURL *directory) {
	NSDirectoryEnumerator<NSURL *> *enumerator = [[NSFileManager defaultManager] enumeratorAtURL:directory
		includingPropertiesForKeys:@[NSURLFileSizeKey, NSURLIsRegularFileKey] options:0 errorHandler:nil];
	unsigned long long total = 0;
	for (NSURL *url in enumerator) {
		NSNumber *regular = nil, *size = nil;
		[url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
		[url getResourceValue:&size forKey:NSURLFileSizeKey error:NULL];
		if (regular.boolValue) total += size.unsignedLongLongValue;
	}
	return total;
}

- (void)liveWaitForPages:(MADViewerController *)viewer timeout:(NSTimeInterval)timeout {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0 &&
		   deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	[self runMainLoopFor:0.2];
}

- (NSString *)livePageStatusLineForIndex:(NSUInteger)index pages:(NSUInteger)pages {
	MADRecordingLabelStatus *reference = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectZero];
	[reference updatePageStatus:MADReportPositionMake(index, pages)];
	NSString *text = reference.attributedText.string ?: @"";
	return [text componentsSeparatedByString:@"\n"].lastObject ?: @"";
}

- (BOOL)liveVisibleSettlementMatchesViewer:(MADViewerController *)viewer
								finalIndex:(NSUInteger)finalIndex
									 pages:(NSUInteger)pages {
	id visible = [viewer visiblePageViewController];
	if (![visible isKindOfClass:[MADDocumentPageController class]]) return NO;
	MADDocumentPageController *page = (MADDocumentPageController *)visible;
	if (viewer.viewControllers.firstObject != page) return NO;
	if ([page pageNumber] != finalIndex + 1) return NO;
	MADPageSlider *slider = (MADPageSlider *)viewer.pageSlider;
	if (slider.currentPageIndex != finalIndex || slider.numberOfPages != pages) return NO;
	MADLabelStatus *label = viewer.labelStatus;
	if (label == nil) return NO;
	NSString *actualLine = [label.attributedText.string componentsSeparatedByString:@"\n"].lastObject ?: @"";
	NSString *expectedLine = [self livePageStatusLineForIndex:finalIndex pages:pages];
	if (![actualLine isEqualToString:expectedLine]) return NO;
	if (gMADBenchDrawnPageNumbers.count == 0) return NO;
	if (gMADBenchDrawnPageNumbers.lastObject.unsignedIntegerValue != finalIndex + 1) return NO;
	if (gMADBenchDrawnControllerAddresses.lastObject.unsignedLongLongValue !=
		(unsigned long long)(uintptr_t)(__bridge void *)page) return NO;
	if (gMADBenchDrawnViewAddresses.lastObject.unsignedLongLongValue !=
		(unsigned long long)(uintptr_t)(__bridge void *)page.documentView) return NO;
	if (!gMADBenchDrawnWindowed.lastObject.boolValue) return NO;
	if (!gMADBenchDrawnRenderOK.lastObject.boolValue) return NO;
	return YES;
}

- (NSMutableDictionary *)liveFinalStateDictionaryForViewer:(MADViewerController *)viewer
												finalIndex:(NSUInteger)finalIndex
													 pages:(NSUInteger)pages
											  finalInputMs:(NSTimeInterval)finalInputMs {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
	BOOL matched = NO;
	double settledAt = 0;
	id matchedVisible = nil;
	NSString *matchedStatusLine = nil;
	NSUInteger matchedSliderIndex = NSNotFound;
	while (deadline.timeIntervalSinceNow > 0) {
		if ([self liveVisibleSettlementMatchesViewer:viewer finalIndex:finalIndex pages:pages]) {
			matched = YES;
			settledAt = MADLiveUptimeMs();
			matchedVisible = [viewer visiblePageViewController];
			NSString *matchedFullStatus = [(MADLabelStatus *)viewer.labelStatus attributedText].string;
			matchedStatusLine = [[matchedFullStatus componentsSeparatedByString:@"\n"].lastObject copy];
			matchedSliderIndex = ((MADPageSlider *)viewer.pageSlider).currentPageIndex;
			break;
		}
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
	}
	if (matched) {
		[self runMainLoopFor:0.25];
	}
	id visible = [viewer visiblePageViewController];
	NSString *postDrainFullStatus = [(MADLabelStatus *)viewer.labelStatus attributedText].string;
	NSString *postDrainStatusLine = [[postDrainFullStatus componentsSeparatedByString:@"\n"].lastObject copy];
	NSUInteger postDrainSliderIndex = ((MADPageSlider *)viewer.pageSlider).currentPageIndex;
	BOOL stable = matched && [self liveVisibleSettlementMatchesViewer:viewer finalIndex:finalIndex pages:pages] &&
		visible == matchedVisible && postDrainSliderIndex == matchedSliderIndex &&
		[postDrainStatusLine isEqualToString:matchedStatusLine];
	MADDocumentPageController *page = [visible isKindOfClass:[MADDocumentPageController class]]
		? (MADDocumentPageController *)visible : nil;
	NSUInteger visibleIndex = NSNotFound;
	NSUInteger visiblePageNumber = 0;
	if (page != nil) {
		visiblePageNumber = [page pageNumber];
		if (visiblePageNumber > 0) visibleIndex = visiblePageNumber - 1;
	}
	MADPageSlider *slider = (MADPageSlider *)viewer.pageSlider;
	MADLabelStatus *label = viewer.labelStatus;
	NSString *actualLine = [label.attributedText.string componentsSeparatedByString:@"\n"].lastObject ?: @"";
	NSString *expectedLine = [self livePageStatusLineForIndex:finalIndex pages:pages];
	NSNumber *requestedNavigation = gMADBenchMovePages.lastObject;
	NSNumber *deliveredNavigation = gMADBenchDeliveredNavigationPages.lastObject;
	NSUInteger requestedNavigationIndex = requestedNavigation != nil ? requestedNavigation.unsignedIntegerValue : NSNotFound;
	NSUInteger deliveredNavigationIndex = deliveredNavigation != nil ? deliveredNavigation.unsignedIntegerValue : NSNotFound;
	NSNumber *drawnPageNumber = gMADBenchDrawnPageNumbers.lastObject;
	NSUInteger renderedPageNumber = drawnPageNumber != nil ? drawnPageNumber.unsignedIntegerValue : 0;
	NSUInteger renderedPageIndex = renderedPageNumber > 0 ? renderedPageNumber - 1 : NSNotFound;
	unsigned long long drawnController = gMADBenchDrawnControllerAddresses.lastObject.unsignedLongLongValue;
	unsigned long long drawnView = gMADBenchDrawnViewAddresses.lastObject.unsignedLongLongValue;
	unsigned long long visibleAddress = page != nil ? (unsigned long long)(uintptr_t)(__bridge void *)page : 0;
	unsigned long long visibleViewAddress = (page != nil && page.documentView != nil)
		? (unsigned long long)(uintptr_t)(__bridge void *)page.documentView : 0;
	BOOL renderedMatchesVisible = page != nil && drawnController == visibleAddress &&
		drawnView == visibleViewAddress && renderedPageNumber == visiblePageNumber &&
		gMADBenchDrawnWindowed.lastObject.boolValue && gMADBenchDrawnRenderOK.lastObject.boolValue;
	BOOL statusSliderAgree = page != nil && visibleIndex == finalIndex &&
		slider.currentPageIndex == finalIndex && slider.numberOfPages == pages &&
		[actualLine isEqualToString:expectedLine];
	NSUInteger navigationCount = gMADBenchMovePages.count;
	NSArray<NSNumber *> *navigationReturns = [gMADBenchNavigationReturns copy] ?: @[];
	NSArray<NSNumber *> *deliveredNavigationPages = [gMADBenchDeliveredNavigationPages copy] ?: @[];
	NSArray<NSString *> *visibleIdentities = [gMADBenchVisibleControllerIdentities copy] ?: @[];
	NSArray<NSNumber *> *renderedPageNumbers = [gMADBenchDrawnPageNumbers copy] ?: @[];
	double settlementMs = matched ? MAX(0.0, settledAt - finalInputMs) : -1.0;
	BOOL strictCorrect = matched && stable && finalIndex == requestedNavigationIndex &&
		finalIndex == deliveredNavigationIndex && statusSliderAgree && renderedMatchesVisible;
	return [@{
		@"finalRequestedIndex": @(finalIndex),
		@"finalRequestedNavigationIndex": @(requestedNavigationIndex),
		@"finalDeliveredIndex": @(deliveredNavigationIndex),
		@"finalDeliveredNavigationIndex": @(deliveredNavigationIndex),
		@"finalVisibleControllerIndex": @(visibleIndex),
		@"finalVisibleControllerPageNumber": @(visiblePageNumber),
		@"finalVisibleControllerIdentity": page != nil ? [NSString stringWithFormat:@"%p", page] : @"",
		@"finalSliderIndex": @(slider.currentPageIndex),
		@"finalSliderNumberOfPages": @(slider.numberOfPages),
		@"finalStatusLine": actualLine,
		@"expectedStatusLine": expectedLine,
		@"finalStatusLineMatches": @([actualLine isEqualToString:expectedLine]),
		@"finalStatusSliderAgree": @(statusSliderAgree),
		@"finalRenderedPageIndex": @(renderedPageIndex),
		@"finalRenderedPageNumber": @(renderedPageNumber),
		@"finalRenderedControllerIdentity": drawnController != 0
			? [NSString stringWithFormat:@"0x%llx", drawnController] : @"",
		@"finalRenderedViewIdentity": drawnView != 0 ? [NSString stringWithFormat:@"0x%llx", drawnView] : @"",
		@"finalRenderedPageMatchesVisible": @(renderedMatchesVisible),
		@"finalRenderedPageWindowed": @(gMADBenchDrawnWindowed.lastObject.boolValue),
		@"finalRenderedPageRenderOK": @(gMADBenchDrawnRenderOK.lastObject.boolValue),
		@"finalStableAfterDrain": @(stable),
		@"finalVisibleControllerStable": @(visible == matchedVisible),
		@"settlementLatencyMs": @(settlementMs),
		@"finalPageCorrect": @(strictCorrect),
		@"finalRequestedNavigationCorrect": @(finalIndex == requestedNavigationIndex),
		@"finalDeliveredNavigationCorrect": @(finalIndex == deliveredNavigationIndex),
		@"navigationDeliveredIndexes": deliveredNavigationPages,
		@"navigationReturns": navigationReturns,
		@"visibleControllerIdentities": visibleIdentities,
		@"renderedPageNumbers": renderedPageNumbers,
		@"drawEvents": @(renderedPageNumbers.count),
	} mutableCopy];
}

- (nullable NSDictionary *)liveRunInteractiveScenarioNamed:(NSString *)name
													viewer:(MADViewerController *)viewer
													 pages:(NSUInteger)pages
												frameCount:(NSUInteger)frameCount
											eventsPerFrame:(NSUInteger)eventsPerFrame
											 indexProvider:(NSUInteger (^)(NSUInteger event))indexProvider {
	id slider = viewer.pageSlider;
	id track = [slider valueForKey:@"slider"];
	if (track == nil || pages == 0) return nil;
	if (eventsPerFrame == 0) eventsPerFrame = 1;
	MADBenchResetVisibilityRecorders();
	NSMutableArray<NSNumber *> *frameTimes = [NSMutableArray array];
	__block NSUInteger frame = 0;
	__block BOOL finished = NO;
	__block NSUInteger finalIndex = 0;
	__block NSTimeInterval finalEventTimeMs = 0;
	__block NSTimeInterval finalInputTimeMs = 0;
	__block double releaseCPUSeconds = -1.0;
	__block double releaseThreadCPUSeconds = -1.0;
	__block double releaseWallMs = -1.0;
	double cpuStartSeconds = MADLiveProcessCPUSeconds();
	double threadCPUStartSeconds = MADLiveThreadCPUSeconds();
	double wallStartMs = MADLiveUptimeMs();
	double memoryBefore = MADLivePhysFootprintMB();
	__weak NSMutableArray<NSNumber *> *weakFrameTimes = frameTimes;
	MADDisplayLinkBlockTarget *target = [[MADDisplayLinkBlockTarget alloc] init];
	target.block = ^(CADisplayLink *link) {
		[weakFrameTimes addObject:@(CACurrentMediaTime())];
		double footprintNow = MADLivePhysFootprintMB();
		if (footprintNow > gMADBenchPeakFootprintMB) gMADBenchPeakFootprintMB = footprintNow;
		NSUInteger requested = 0;
		NSTimeInterval eventTime = 0;
		for (NSUInteger eventOffset = 0; eventOffset < eventsPerFrame; eventOffset++) {
			NSUInteger eventIndex = frame * eventsPerFrame + eventOffset;
			requested = indexProvider(eventIndex);
			if (requested == NSNotFound) requested = 0;
			if (requested >= pages) requested = pages - 1;
			eventTime = MADLiveUptimeMs();
			[gMADBenchEventTimesMs addObject:@(eventTime)];
			[gMADBenchEventPages addObject:@(requested)];
			[track setValue:@((float)requested) forKey:@"value"];
			[track sendActionsForControlEvents:UIControlEventValueChanged];
		}
		BOOL last = (frame + 1 >= frameCount);
		if (last) {
			finalIndex = requested;
			finalEventTimeMs = eventTime;
			finalInputTimeMs = MADLiveUptimeMs();
			[track sendActionsForControlEvents:UIControlEventTouchUpInside];
			releaseCPUSeconds = MADLiveProcessCPUSeconds();
			releaseThreadCPUSeconds = MADLiveThreadCPUSeconds();
			releaseWallMs = MADLiveUptimeMs();
			finished = YES;
			[link invalidate];
		}
		frame++;
	};
	CADisplayLink *link = [CADisplayLink displayLinkWithTarget:target selector:@selector(fire:)];
	[link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20.0];
	while (!finished && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
	}
	[link invalidate];
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	[result addEntriesFromDictionary:[self liveFinalStateDictionaryForViewer:viewer
																 finalIndex:finalIndex
																	  pages:pages
															   finalInputMs:finalInputTimeMs]];
	NSTimeInterval lastMoveTime = gMADBenchMoveTimesMs.lastObject.doubleValue;
	NSMutableArray<NSNumber *> *intervals = [NSMutableArray array];
	for (NSUInteger i = 1; i < frameTimes.count; i++) {
		[intervals addObject:@((frameTimes[i].doubleValue - frameTimes[i - 1].doubleValue) * 1000.0)];
	}
	double cpuAfterSettlementSeconds = MADLiveProcessCPUSeconds();
	double threadCPUAfterSettlementSeconds = MADLiveThreadCPUSeconds();
	// Include queued post-release work (thumbnail encoding, deferred draws, teardown)
	// in the same sequence before ending the CPU window.
	[self runMainLoopFor:0.5];
	double cpuEndSeconds = MADLiveProcessCPUSeconds();
	double threadCPUEndSeconds = MADLiveThreadCPUSeconds();
	double wallEndMs = MADLiveUptimeMs();
	double memoryAfter = MADLivePhysFootprintMB();
	double idleStartCPUSeconds = cpuEndSeconds;
	double idleStartThreadCPUSeconds = threadCPUEndSeconds;
	double idleStartFootprintMB = memoryAfter;
	double idleStartMs = MADLiveUptimeMs();
	[self runMainLoopFor:1.0];
	double idleEndCPUSeconds = MADLiveProcessCPUSeconds();
	double idleEndThreadCPUSeconds = MADLiveThreadCPUSeconds();
	double idleEndMs = MADLiveUptimeMs();
	double idleFootprintEndMB = MADLivePhysFootprintMB();
	NSSet<NSNumber *> *requestedPages = [NSSet setWithArray:gMADBenchMovePages];
	NSSet<NSNumber *> *deliveredPages = [NSSet setWithArray:gMADBenchDeliveredNavigationPages];
	NSSet<NSString *> *controllerIdentities = [NSSet setWithArray:gMADBenchVisibleControllerIdentities];
	NSArray<NSNumber *> *navigationMoveTimes = [gMADBenchMoveTimesMs copy] ?: @[];
	NSArray<NSNumber *> *navigationMoveIndexes = [gMADBenchMovePages copy] ?: @[];
	NSArray<NSNumber *> *renderedPageNumbers = [gMADBenchDrawnPageNumbers copy] ?: @[];
	NSArray<NSNumber *> *drawDurations = [gMADBenchDrawnDurationsMs copy] ?: @[];
	double activeWallMs = wallEndMs - wallStartMs;
	double idleWallMs = MAX(1.0, idleEndMs - idleStartMs);
	[result addEntriesFromDictionary:@{
		@"name": name,
		@"pages": @(pages),
		@"frameCount": @(frameCount),
		@"eventsPerFrame": @(eventsPerFrame),
		@"framesDelivered": @(frameTimes.count),
		@"eventsIssued": @(gMADBenchEventTimesMs.count),
		@"movePageCalls": @(gMADBenchMovePages.count),
		@"navigationRequests": @(gMADBenchMovePages.count),
		@"distinctRequestedPages": @(requestedPages.count),
		@"distinctDeliveredPages": @(deliveredPages.count),
		@"distinctInstalledPageControllers": @(controllerIdentities.count),
		@"drawEvents": @(renderedPageNumbers.count),
		@"obsoleteDrawEvents": @(gMADBenchObsoleteDrawEvents),
		@"drawDurationMs": MADBenchLatencyStatsDetailed(drawDurations),
		@"thumbnailCalls": @(gMAD3E3B2ThumbnailCalls),
		@"thumbnailNonNilCalls": @(gMAD3E3B2ThumbnailNonNilCalls),
		@"thumbnailMainThreadMs": @(gMAD3E3B2ThumbnailDurationMs),
		@"finalDeliveryLatencyMs": @(MAX(0.0, lastMoveTime - finalEventTimeMs)),
		@"finalInputToNavigationMs": @(MAX(0.0, lastMoveTime - finalInputTimeMs)),
		@"frameInterval": MADBenchLatencyStatsDetailed(intervals),
		@"frameIntervalsMs": intervals,
		@"movePageTimestampsMs": navigationMoveTimes,
		@"movePageIndexes": navigationMoveIndexes,
		@"renderedPageNumbers": renderedPageNumbers,
		@"memoryBeforeMB": @(memoryBefore),
		@"memoryAfterMB": @(memoryAfter),
		@"memoryPeakDuringMB": @(gMADBenchPeakFootprintMB),
		@"activeWallMs": @(activeWallMs),
		@"processCPUSeconds": @(releaseCPUSeconds >= 0.0 && cpuEndSeconds >= 0.0 ? cpuEndSeconds - cpuStartSeconds : -1.0),
		@"mainThreadCPUSeconds": @(threadCPUEndSeconds >= 0.0 && threadCPUStartSeconds >= 0.0 ? threadCPUEndSeconds - threadCPUStartSeconds : -1.0),
		@"processCPUSecondsThroughSettlement": @(cpuAfterSettlementSeconds >= 0.0 && cpuStartSeconds >= 0.0 ? cpuAfterSettlementSeconds - cpuStartSeconds : -1.0),
		@"processCPUSecondsAfterRelease": @(releaseCPUSeconds >= 0.0 && cpuEndSeconds >= 0.0 ? cpuEndSeconds - releaseCPUSeconds : -1.0),
		@"processCPUSecondsPostSettlementDrain": @(cpuAfterSettlementSeconds >= 0.0 && cpuEndSeconds >= 0.0 ? cpuEndSeconds - cpuAfterSettlementSeconds : -1.0),
		@"mainThreadCPUSecondsAfterRelease": @(releaseThreadCPUSeconds >= 0.0 && threadCPUEndSeconds >= 0.0 ? threadCPUEndSeconds - releaseThreadCPUSeconds : -1.0),
		@"releaseWallMs": @(releaseWallMs),
		@"idleWindowMs": @(idleWallMs),
		@"idleProcessCPUSeconds": @(idleEndCPUSeconds >= 0.0 && idleStartCPUSeconds >= 0.0 ? idleEndCPUSeconds - idleStartCPUSeconds : -1.0),
		@"idleMainThreadCPUSeconds": @(idleEndThreadCPUSeconds >= 0.0 && idleStartThreadCPUSeconds >= 0.0 ? idleEndThreadCPUSeconds - idleStartThreadCPUSeconds : -1.0),
		@"idleProcessCPUPercent": @(idleEndCPUSeconds >= 0.0 && idleStartCPUSeconds >= 0.0 ? (idleEndCPUSeconds - idleStartCPUSeconds) / (idleWallMs / 1000.0) * 100.0 : -1.0),
		@"idleFootprintBeforeMB": @(idleStartFootprintMB),
		@"idleFootprintAfterMB": @(idleFootprintEndMB),
		@"idleFootprintDeltaMB": @(idleFootprintEndMB - idleStartFootprintMB),
	}];
	MADBenchClearVisibilityRecorders();
	return [result copy];
}

- (nullable NSDictionary *)liveRunDirectPageEntryForViewer:(MADViewerController *)viewer
													  pages:(NSUInteger)pages
													   text:(NSString *)text
											  expectedIndex:(NSUInteger)expectedIndex {
	if (viewer == nil || pages == 0) return nil;
	MADBenchResetVisibilityRecorders();
	double cpuStart = MADLiveProcessCPUSeconds();
	double threadStart = MADLiveThreadCPUSeconds();
	double wallStart = MADLiveUptimeMs();
	NSTimeInterval inputMs = MADLiveUptimeMs();
	BOOL accepted = [viewer goToPageNumberText:text];
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	[result addEntriesFromDictionary:[self liveFinalStateDictionaryForViewer:viewer
																 finalIndex:expectedIndex
																	  pages:pages
															   finalInputMs:inputMs]];
	double cpuEnd = MADLiveProcessCPUSeconds();
	double threadEnd = MADLiveThreadCPUSeconds();
	double wallEnd = MADLiveUptimeMs();
	[result addEntriesFromDictionary:@{
		@"name": @"directPageEntry",
		@"pages": @(pages),
		@"inputText": text ?: @"",
		@"inputAccepted": @(accepted),
		@"movePageCalls": @(gMADBenchMovePages.count),
		@"finalDeliveryLatencyMs": @(gMADBenchMoveTimesMs.count > 0 ? MAX(0.0, gMADBenchMoveTimesMs.lastObject.doubleValue - inputMs) : -1.0),
		@"movePageTimestampsMs": [gMADBenchMoveTimesMs copy],
		@"movePageIndexes": [gMADBenchMovePages copy],
		@"obsoleteDrawEvents": @(gMADBenchObsoleteDrawEvents),
		@"thumbnailCalls": @(gMAD3E3B2ThumbnailCalls),
		@"thumbnailMainThreadMs": @(gMAD3E3B2ThumbnailDurationMs),
		@"activeWallMs": @(wallEnd - wallStart),
		@"processCPUSeconds": @(cpuEnd >= 0.0 && cpuStart >= 0.0 ? cpuEnd - cpuStart : -1.0),
		@"mainThreadCPUSeconds": @(threadEnd >= 0.0 && threadStart >= 0.0 ? threadEnd - threadStart : -1.0),
	}];
	MADBenchClearVisibilityRecorders();
	return [result copy];
}

- (void)testLiveEmployeesInteractiveNavigationBaselineAndCorrected {
	NSDictionary *config = [self liveWorkflowConfig];
	NSURL *directory = [self liveWorkflowDirectory];
	if (config == nil) {
		XCTSkip(@"Stage the private live fixture/config in MADUX3LiveEmployees first.");
	}
	NSURL *madURL = [directory URLByAppendingPathComponent:config[@"filename"] ?: @"Employees.mad"];
	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"open failed: %@", error);
	XCTAssertTrue(document.resultVerified, @"interactive benchmark requires the verified offline publication");
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
	UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
									: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
	window.frame = CGRectMake(0, 0, 402, 874);
	window.rootViewController = viewer;
	[viewer loadViewIfNeeded];
	[window makeKeyAndVisible];
	double displayStart = MADLiveUptimeMs();
	[self runMainLoopFor:0.25];
	if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
		[viewer viewDidAppear:NO];
	}
	[self liveWaitForPages:viewer timeout:180.0];
	double firstDisplayMs = MADLiveUptimeMs() - displayStart;
	NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
	XCTAssertGreaterThan(pages, (NSUInteger)100);
	XCTAssertNotNil(viewer.labelStatus);
	XCTAssertFalse(viewer.labelStatus.isDisplayingErrorStatus,
				   @"benchmark viewer showed an error status: %@", viewer.labelStatus.attributedText.string);

	Method original = class_getInstanceMethod([MADViewerController class], @selector(moveToPageAtIndex:));
	Method replacement = class_getInstanceMethod([MADViewerController class], @selector(madbench_moveToPageAtIndex:));
	Method drawOriginal = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
	Method drawReplacement = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
	XCTAssertTrue(original != NULL && replacement != NULL);
	XCTAssertTrue(drawOriginal != NULL && drawReplacement != NULL);
	BOOL swizzled = NO;
	BOOL drawSwizzled = NO;
	if (original != NULL && replacement != NULL) {
		method_exchangeImplementations(original, replacement);
		swizzled = YES;
	}
	if (drawOriginal != NULL && drawReplacement != NULL) {
		method_exchangeImplementations(drawOriginal, drawReplacement);
		drawSwizzled = YES;
	}

	NSMutableDictionary<NSString *, id> *scenarios = [NSMutableDictionary dictionary];
	@try {
		__block uint64_t randomState = 0x9E3779B97F4A7C15ULL;
		NSUInteger (^randomIndex)(NSUInteger, NSUInteger) = ^NSUInteger(NSUInteger lower, NSUInteger span) {
			randomState = randomState * 6364136223846793005ULL + 1442695040888963407ULL;
			uint64_t r = randomState >> 33;
			return span > 0 ? lower + (NSUInteger)(r % (uint64_t)span) : lower;
		};
		scenarios[@"slowScrub"] = [self liveRunInteractiveScenarioNamed:@"slowScrub"
																	 viewer:viewer
																	  pages:pages
																 frameCount:120
															 eventsPerFrame:1
															  indexProvider:^NSUInteger(NSUInteger frameIndex) {
			NSUInteger start = MIN((NSUInteger)1200, pages - 1);
			return MIN(start + frameIndex * 8, pages - 1);
		}] ?: @{};
		randomState = 0x12345ULL;
		scenarios[@"rapidScrub"] = [self liveRunInteractiveScenarioNamed:@"rapidScrub"
																	  viewer:viewer
																	   pages:pages
																  frameCount:180
															 eventsPerFrame:1
															   indexProvider:^NSUInteger(NSUInteger __unused frameIndex) {
			return randomIndex(0, pages);
		}] ?: @{};
		randomState = 0xABCDEFULL;
		scenarios[@"nearEndScrub"] = [self liveRunInteractiveScenarioNamed:@"nearEndScrub"
																		viewer:viewer
																		 pages:pages
																	frameCount:120
																eventsPerFrame:1
																 indexProvider:^NSUInteger(NSUInteger frameIndex) {
			NSUInteger lower = pages > 500 ? pages - 500 : 0;
			if (frameIndex + 1 == 120) return pages - 1;
			return randomIndex(lower, pages - lower);
		}] ?: @{};
		randomState = 0x777777ULL;
		scenarios[@"burstScrub"] = [self liveRunInteractiveScenarioNamed:@"burstScrub"
																	   viewer:viewer
																		pages:pages
																   frameCount:120
															  eventsPerFrame:4
																indexProvider:^NSUInteger(NSUInteger event) {
			NSUInteger start = MIN((NSUInteger)4000, pages - 1);
			return MIN(start + event * 2, pages - 1);
		}] ?: @{};
		scenarios[@"reverseScrub"] = [self liveRunInteractiveScenarioNamed:@"reverseScrub"
																	  viewer:viewer
																	   pages:pages
																  frameCount:120
															 eventsPerFrame:1
															   indexProvider:^NSUInteger(NSUInteger frameIndex) {
			NSUInteger start = MIN((NSUInteger)5000, pages - 1);
			NSUInteger step = MIN((NSUInteger)20, start);
			NSUInteger offset = frameIndex * step;
			return offset >= start ? 0 : start - offset;
		}] ?: @{};

		// Ordinary page turns through the same controller path a swipe completion uses.
		NSMutableDictionary<NSString *, id> *pageTurnScenario = nil;
		if (swizzled) {
			NSUInteger turnStart = pages > 200 ? pages / 2 : 0;
			NSUInteger turnCount = 60;
			NSUInteger finalTurnIndex = MIN(turnStart + turnCount - 1, pages - 1);
			MADBenchResetVisibilityRecorders();
			NSMutableArray<NSNumber *> *frameTimes = [NSMutableArray array];
			__block NSUInteger frame = 0;
			__block BOOL finished = NO;
			__block NSTimeInterval finalTurnInputMs = 0;
			double memoryBefore = MADLivePhysFootprintMB();
			MADDisplayLinkBlockTarget *turnTarget = [[MADDisplayLinkBlockTarget alloc] init];
			turnTarget.block = ^(CADisplayLink *link) {
				[frameTimes addObject:@(CACurrentMediaTime())];
				NSUInteger page = MIN(turnStart + frame, pages - 1);
				if (frame + 1 >= turnCount) finalTurnInputMs = MADLiveUptimeMs();
				[viewer moveToPageAtIndex:page];
				[viewer pageViewController:viewer didFinishAnimating:YES previousViewControllers:@[] transitionCompleted:YES];
				if (frame + 1 >= turnCount) {
					finished = YES;
					[link invalidate];
				}
				frame++;
			};
			CADisplayLink *turnLink = [CADisplayLink displayLinkWithTarget:turnTarget selector:@selector(fire:)];
			[turnLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
			NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
			while (!finished && deadline.timeIntervalSinceNow > 0) {
				[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
										 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
			}
			[turnLink invalidate];
			NSMutableDictionary *turnFinal = [self liveFinalStateDictionaryForViewer:viewer
																		 finalIndex:finalTurnIndex
																			  pages:pages
																	   finalInputMs:finalTurnInputMs];
			NSMutableArray<NSNumber *> *intervals = [NSMutableArray array];
			for (NSUInteger i = 1; i < frameTimes.count; i++) {
				[intervals addObject:@((frameTimes[i].doubleValue - frameTimes[i - 1].doubleValue) * 1000.0)];
			}
			pageTurnScenario = [NSMutableDictionary dictionary];
			[pageTurnScenario addEntriesFromDictionary:turnFinal];
			[pageTurnScenario addEntriesFromDictionary:@{
				@"name": @"ordinaryPageTurns",
				@"pages": @(pages),
				@"turnCount": @(turnCount),
				@"framesDelivered": @(frameTimes.count),
				@"movePageCalls": @(gMADBenchMovePages.count),
				@"firstPage": gMADBenchMovePages.firstObject ?: @0,
				@"lastPage": gMADBenchMovePages.lastObject ?: @0,
				@"frameInterval": MADBenchLatencyStatsDetailed(intervals),
				@"frameIntervalsMs": intervals,
				@"memoryBeforeMB": @(memoryBefore),
				@"memoryAfterMB": @(MADLivePhysFootprintMB()),
			}];
			MADBenchClearVisibilityRecorders();
		}
		scenarios[@"ordinaryPageTurns"] = pageTurnScenario ?: @{};

		scenarios[@"directPageEntry"] = [self liveRunDirectPageEntryForViewer:viewer
																	   pages:pages
																		text:@"1,234"
															   expectedIndex:MIN((NSUInteger)1233, pages - 1)] ?: @{};

		// Scrub following page zoom: the navigation copies the visible scroller's
		// zoom into each replacement page controller.
		id preZoomVisible = [viewer visiblePageViewController];
		UIScrollView *preZoomScroller = [preZoomVisible isKindOfClass:[MADDocumentPageController class]]
			? [(MADDocumentPageController *)preZoomVisible documentScroller] : nil;
		[self runMainLoopFor:0.1];
		if (preZoomScroller == nil && [preZoomVisible isKindOfClass:[MADDocumentPageController class]]) {
			preZoomScroller = [(MADDocumentPageController *)preZoomVisible documentScroller];
		}
		[preZoomScroller setZoomScale:2.0 animated:NO];
		[self runMainLoopFor:0.1];
		double initialZoomScale = preZoomScroller.zoomScale;
		NSMutableDictionary *zoomScenario = [[self liveRunInteractiveScenarioNamed:@"scrubAfterZoom"
																				viewer:viewer
																				 pages:pages
																			frameCount:60
																	   eventsPerFrame:1
																		 indexProvider:^NSUInteger(NSUInteger frameIndex) {
			NSUInteger start = MIN((NSUInteger)3000, pages - 1);
			return MIN(start + frameIndex * 50, pages - 1);
		}] mutableCopy] ?: [NSMutableDictionary dictionary];
		id postZoomVisible = [viewer visiblePageViewController];
		UIScrollView *postZoomScroller = [postZoomVisible isKindOfClass:[MADDocumentPageController class]]
			? [(MADDocumentPageController *)postZoomVisible documentScroller] : nil;
		double finalZoomScale = postZoomScroller.zoomScale;
		zoomScenario[@"initialZoomScale"] = @(initialZoomScale);
		zoomScenario[@"finalZoomScale"] = @(finalZoomScale);
		zoomScenario[@"zoomPreserved"] = @(initialZoomScale >= 1.99 && fabs(finalZoomScale - 2.0) < 0.05);
		scenarios[@"scrubAfterZoom"] = zoomScenario;

		for (NSString *name in @[@"slowScrub", @"rapidScrub", @"nearEndScrub", @"burstScrub",
								 @"reverseScrub", @"ordinaryPageTurns", @"directPageEntry", @"scrubAfterZoom"]) {
			NSDictionary *scenario = scenarios[name];
			XCTAssertGreaterThan(scenario.count, 0u, @"missing scenario %@", name);
			XCTAssertEqualObjects(scenario[@"finalPageCorrect"], @YES,
								  @"%@ did not settle on the requested visible/rendered page: %@", name, scenario);
			XCTAssertEqualObjects(scenario[@"finalStatusSliderAgree"], @YES, @"%@ status/slider disagree", name);
			XCTAssertEqualObjects(scenario[@"finalRenderedPageMatchesVisible"], @YES, @"%@ final rendered page mismatch", name);
			XCTAssertEqualObjects(scenario[@"finalStableAfterDrain"], @YES, @"%@ final page not stable after drain", name);
			XCTAssertEqualObjects(scenario[@"finalStatusLine"], scenario[@"expectedStatusLine"], @"%@ status line mismatch", name);
			XCTAssertGreaterThanOrEqual([scenario[@"settlementLatencyMs"] doubleValue], 0.0, @"%@ missing settlement time", name);
		}
		XCTAssertEqualObjects(scenarios[@"scrubAfterZoom"][@"zoomPreserved"], @YES,
							  @"scrub following page zoom did not preserve zoom: %@", scenarios[@"scrubAfterZoom"]);
	} @finally {
		if (drawSwizzled) method_exchangeImplementations(drawReplacement, drawOriginal);
		if (swizzled) method_exchangeImplementations(replacement, original);
		MADBenchClearVisibilityRecorders();
	}

	NSString *tag = config[@"benchTag"] ?: @"run";
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"simulatorDevice": NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"unknown",
		@"benchTag": tag,
		@"rows": @(document.currentResult.numberOfRows),
		@"pages": @(pages),
		@"warmFirstDisplayMs": @(firstDisplayMs),
		@"memoryStartMB": @(MADLivePhysFootprintMB()),
		@"scenarios": scenarios,
		@"sourceActivity": @"offline benchmark; verified cache reused; no refresh performed",
	};
	NSString *outputName = [NSString stringWithFormat:@"interactive-%@.plist", tag];
	NSURL *outputURL = [directory URLByAppendingPathComponent:outputName];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3 INTERACTIVE %@: pages=%lu firstDisplay=%.1fms output=%@",
		  tag, (unsigned long)pages, firstDisplayMs, outputURL.path);
	window.hidden = YES;
	[self liveCloseDocument:document];
}

- (void)testLiveEmployeesFirstDisplayPhaseMeasurement {
	double processAgeStartMs = MADLiveProcessAgeMs();
	NSDictionary *config = [self liveWorkflowConfig];
	NSURL *directory = [self liveWorkflowDirectory];
	if (config == nil) {
		XCTSkip(@"Stage the private live fixture/config in MADUX3LiveEmployees first.");
	}
	NSURL *madURL = [directory URLByAppendingPathComponent:config[@"filename"] ?: @"Employees.mad"];
	NSError *error = nil;
	double openStart = MADLiveUptimeMs();
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	BOOL opened = [self liveOpenDocument:document];
	double openMs = MADLiveUptimeMs() - openStart;
	XCTAssertTrue(opened, @"open failed: %@", error);
	XCTAssertTrue(document.resultVerified, @"phase measurement requires a verified offline publication");
	double verifyStart = MADLiveUptimeMs();
	NSError *verifyError = nil;
	BOOL verified = [document verifyCurrentResultForExportWithError:&verifyError];
	double verificationMs = MADLiveUptimeMs() - verifyStart;
	XCTAssertTrue(verified, @"%@", verifyError);

	double viewerStart = MADLiveUptimeMs();
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	double controllerConstructMs = MADLiveUptimeMs() - viewerStart;
	double viewLoadStart = MADLiveUptimeMs();
	[viewer loadViewIfNeeded];
	double viewLoadMs = MADLiveUptimeMs() - viewLoadStart;

	Method drawOriginal = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
	Method drawReplacement = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
	if (drawOriginal != NULL && drawReplacement != NULL) {
		method_exchangeImplementations(drawOriginal, drawReplacement);
	}
	MADBenchResetVisibilityRecorders();
	UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
	UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
									: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
	window.frame = CGRectMake(0, 0, 402, 874);
	window.rootViewController = viewer;
	double displayStart = MADLiveUptimeMs();
	[window makeKeyAndVisible];
	BOOL manualAppear = NO;
	double pagesReadyMs = -1.0;
	double layoutPagesAvailableMs = -1.0;
	double firstDrawMs = -1.0;
	double firstVisibleSettlementMs = -1.0;
	double settleStart = displayStart;
	NSDate *manualAppearWindow = [NSDate dateWithTimeIntervalSinceNow:0.25];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
	NSUInteger pages = 0;
	while (deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
		double elapsed = MADLiveUptimeMs() - displayStart;
		if (layoutPagesAvailableMs < 0 && document.numberOfPages > 0) {
			layoutPagesAvailableMs = elapsed;
		}
		if (!manualAppear && pages == 0 && elapsed >= 250.0) {
			manualAppear = YES;
			[viewer viewDidAppear:NO];
		}
		pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		if (pagesReadyMs < 0 && pages > 0) pagesReadyMs = elapsed;
		if (firstDrawMs < 0 && gMADBenchDrawnPageNumbers.count > 0) firstDrawMs = elapsed;
		if (pages > 0 && firstVisibleSettlementMs < 0 &&
			[self liveVisibleSettlementMatchesViewer:viewer finalIndex:0 pages:pages]) {
			firstVisibleSettlementMs = elapsed;
			settleStart = MADLiveUptimeMs();
			break;
		}
	}
	(void)manualAppearWindow;
	id settledVisible = [viewer visiblePageViewController];
	NSString *settledStatus = [[(MADLabelStatus *)viewer.labelStatus attributedText].string copy];
	NSUInteger settledSlider = ((MADPageSlider *)viewer.pageSlider).currentPageIndex;
	[self runMainLoopFor:0.25];
	BOOL stable = pages > 0 && firstVisibleSettlementMs >= 0 &&
		[self liveVisibleSettlementMatchesViewer:viewer finalIndex:0 pages:pages] &&
		[viewer visiblePageViewController] == settledVisible &&
		((MADPageSlider *)viewer.pageSlider).currentPageIndex == settledSlider &&
		[[[(MADLabelStatus *)viewer.labelStatus attributedText].string copy] isEqualToString:settledStatus];
	double stableAfterMs = MADLiveUptimeMs() - displayStart;
	if (drawOriginal != NULL && drawReplacement != NULL) {
		method_exchangeImplementations(drawReplacement, drawOriginal);
	}
	NSString *tag = config[@"benchTag"] ?: @"run";
	NSDictionary *result = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"simulatorDevice": NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"unknown",
		@"benchTag": tag,
		@"pages": @(pages),
		@"processAgeAtTestStartMs": @(processAgeStartMs),
		@"openMs": @(openMs),
		@"verificationMs": @(verificationMs),
		@"controllerConstructMs": @(controllerConstructMs),
		@"viewLoadMs": @(viewLoadMs),
		@"manualViewDidAppearCalled": @(manualAppear),
		@"layoutPagesAvailableMs": @(layoutPagesAvailableMs),
		@"pagesReadyMs": @(pagesReadyMs),
		@"firstDrawMs": @(firstDrawMs),
		@"firstVisibleSettlementMs": @(firstVisibleSettlementMs),
		@"stableAfterDrainMs": @(stableAfterMs),
		@"finalStable": @(stable),
		@"warmFirstDisplayMs": @(firstVisibleSettlementMs >= 0 ? firstVisibleSettlementMs : (MADLiveUptimeMs() - displayStart)),
	};
	NSString *outputName = [NSString stringWithFormat:@"first-display-%@.plist", tag];
	NSURL *outputURL = [directory URLByAppendingPathComponent:outputName];
	XCTAssertTrue([result writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3 FIRST DISPLAY %@: %@", tag, result);
	window.hidden = YES;
	MADBenchClearVisibilityRecorders();
	[self liveCloseDocument:document];
}

- (void)testLiveEmployeesPagingBenchmarkRealLayout {
	NSDictionary *config = [self liveWorkflowConfig];
	NSURL *directory = [self liveWorkflowDirectory];
	if (config == nil) {
		XCTSkip(@"Stage the private live fixture/config in MADUX3LiveEmployees first.");
	}
	NSURL *madURL = [directory URLByAppendingPathComponent:config[@"filename"] ?: @"Employees.mad"];
	NSError *error = nil;

	// Warm first display: existing layout/index caches from phase C.
	double memoryBefore = MADLivePhysFootprintMB();
	double openStart = MADLiveUptimeMs();
	MADocument *warmDocument = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:warmDocument], @"warm open failed: %@", error);
	double warmOpenMs = MADLiveUptimeMs() - openStart;
	MADViewerController *warmViewer = [MADViewerController newViewerController:warmDocument];
	[warmViewer loadViewIfNeeded];
	double warmDisplayStart = MADLiveUptimeMs();
	[warmViewer viewDidAppear:NO];
	[self liveWaitForPages:warmViewer timeout:180.0];
	double warmFirstDisplayMs = MADLiveUptimeMs() - warmDisplayStart;
	NSUInteger warmPages = [[warmViewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
	double warmDrawStart = MADLiveUptimeMs();
	NSError *pageError = nil;
	UIImage *warmFirstImage = [self liveRenderPage:0 document:warmDocument viewer:warmViewer errorOut:&pageError];
	double warmFirstDrawMs = MADLiveUptimeMs() - warmDrawStart;
	XCTAssertTrue([self liveImageHasInk:warmFirstImage]);
	NSURL *cacheDirectory = warmDocument.urlDataTableCache.URLByDeletingLastPathComponent;
	[self liveCloseDocument:warmDocument];

	// Cold first display: remove this document's layout/index caches and format again.
	NSArray<NSURL *> *cacheFiles = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:cacheDirectory
		includingPropertiesForKeys:nil options:0 error:NULL];
	for (NSURL *url in cacheFiles) {
		if ([url.pathExtension isEqualToString:@"madac"]) {
			[[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
		}
	}
	openStart = MADLiveUptimeMs();
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"cold open failed: %@", error);
	double coldOpenMs = MADLiveUptimeMs() - openStart;
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	double coldDisplayStart = MADLiveUptimeMs();
	[viewer viewDidAppear:NO];
	[self liveWaitForPages:viewer timeout:180.0];
	double coldFirstDisplayMs = MADLiveUptimeMs() - coldDisplayStart;
	NSUInteger pages = document.numberOfPages;
	NSUInteger rows = document.currentResult.numberOfRows;
	XCTAssertEqual(pages, warmPages);
	XCTAssertGreaterThan(pages, (NSUInteger)0);
	pageError = nil;
	double coldDrawStart = MADLiveUptimeMs();
	UIImage *coldFirstImage = [self liveRenderPage:0 document:document viewer:viewer errorOut:&pageError];
	double coldFirstDrawMs = MADLiveUptimeMs() - coldDrawStart;
	XCTAssertTrue([self liveImageHasInk:coldFirstImage]);
	double memoryAfterCold = MADLivePhysFootprintMB();

	// Random seeks: deterministic sample across all pages plus the final 10%.
	NSUInteger sampleCount = 80;
	NSMutableArray<NSNumber *> *pagesSampled = [NSMutableArray arrayWithCapacity:sampleCount];
	uint64_t state = 0x555833ULL;
	for (NSUInteger i = 0; i < sampleCount; i++) {
		state = state * 6364136223846793005ULL + 1442695040888963407ULL;
		uint64_t r = state >> 33;
		NSUInteger pageIndex;
		if (i % 2 == 0) pageIndex = (NSUInteger)(r % (uint64_t)pages);
		else {
			NSUInteger tailStart = pages > 10 ? pages - pages / 10 : 0;
			pageIndex = tailStart + (NSUInteger)(r % (uint64_t)MAX(pages - tailStart, (NSUInteger)1));
			if (pageIndex >= pages) pageIndex = pages - 1;
		}
		[pagesSampled addObject:@(pageIndex)];
	}
	if (pages > 0) [pagesSampled replaceObjectAtIndex:0 withObject:@(pages - 1)];
	MADReportFormatter *formatter = document.reportFormatter;
	NSDictionary *results = nil;
	NSMutableArray<NSDictionary *> *passResults = [NSMutableArray array];
	for (NSUInteger pass = 0; pass < 2; pass++) {
		NSMutableArray<NSNumber *> *layoutLookupSamples = [NSMutableArray arrayWithCapacity:sampleCount];
		NSMutableArray<NSNumber *> *controllerLookupSamples = [NSMutableArray arrayWithCapacity:sampleCount];
		NSMutableArray<NSNumber *> *drawSamples = [NSMutableArray arrayWithCapacity:sampleCount];
		for (NSNumber *number in pagesSampled) {
			NSUInteger pageIndex = number.unsignedIntegerValue;
			double t0 = MADLiveUptimeMs();
			NSEnumerator<__kindof MADSectionRepresentation *> *pageLayout = [formatter layoutEnumerator:pageIndex];
			NSUInteger sectionCount = 0;
			for (__kindof MADSectionRepresentation *section in pageLayout) { (void)section; sectionCount++; }
			double layoutMs = MADLiveUptimeMs() - t0;
			XCTAssertGreaterThan(sectionCount, (NSUInteger)0);
			t0 = MADLiveUptimeMs();
			MADPageViewAttributes *attributes = [[MADPageViewAttributes alloc]
				initWithCurrentPage:pageIndex + 1 total:pages size:document.paperSize];
			MADDocumentPageController *controller = [MADDocumentPageController
				newDocumentPageController:document pageAttributes:attributes];
			controller.delegate = (id)viewer;
			[controller loadViewIfNeeded];
			UIView *pageView = controller.documentView;
			double lookupMs = MADLiveUptimeMs() - t0;
			XCTAssertNotNil(pageView);
			t0 = MADLiveUptimeMs();
			UIGraphicsBeginImageContextWithOptions(pageView.bounds.size, YES, 1.0);
			[[UIColor whiteColor] setFill];
			CGContextFillRect(UIGraphicsGetCurrentContext(), pageView.bounds);
			[(MADReportPageView *)pageView drawRect:pageView.bounds];
			UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
			UIGraphicsEndImageContext();
			double drawMs = MADLiveUptimeMs() - t0;
			XCTAssertNil(((MADReportPageView *)pageView).renderError);
			XCTAssertNotNil(image);
			[layoutLookupSamples addObject:@(layoutMs)];
			[controllerLookupSamples addObject:@(lookupMs)];
			[drawSamples addObject:@(drawMs)];
		}
		[passResults addObject:@{
			@"pass": @(pass),
			@"layoutLookup": MADLiveLatencyStats(layoutLookupSamples),
			@"controllerLookup": MADLiveLatencyStats(controllerLookupSamples),
			@"visibleDraw": MADLiveLatencyStats(drawSamples),
		}];
	}

	// Sequential page draw (stall proxy) over 30 adjacent pages near the middle.
	NSMutableArray<NSNumber *> *scrollSamples = [NSMutableArray arrayWithCapacity:30];
	NSUInteger scrollStart = pages > 60 ? pages / 2 : 0;
	for (NSUInteger offset = 0; offset < 30 && scrollStart + offset < pages; offset++) {
		NSUInteger pageIndex = scrollStart + offset;
		MADPageViewAttributes *attributes = [[MADPageViewAttributes alloc]
			initWithCurrentPage:pageIndex + 1 total:pages size:document.paperSize];
		MADDocumentPageController *controller = [MADDocumentPageController
			newDocumentPageController:document pageAttributes:attributes];
		controller.delegate = (id)viewer;
		[controller loadViewIfNeeded];
		UIView *pageView = controller.documentView;
		double t0 = MADLiveUptimeMs();
		UIGraphicsBeginImageContextWithOptions(pageView.bounds.size, YES, 1.0);
		[[UIColor whiteColor] setFill];
		CGContextFillRect(UIGraphicsGetCurrentContext(), pageView.bounds);
		[(MADReportPageView *)pageView drawRect:pageView.bounds];
		UIGraphicsEndImageContext();
		[scrollSamples addObject:@(MADLiveUptimeMs() - t0)];
	}

	double memoryAfterSeeks = MADLivePhysFootprintMB();
	unsigned long long storageBytes = MADLiveDirectoryBytes(cacheDirectory);
	results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"simulatorDevice": NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"unknown",
		@"rows": @(rows),
		@"pages": @(pages),
		@"coldOpenMs": @(coldOpenMs),
		@"warmOpenMs": @(warmOpenMs),
		@"coldFirstDisplayMs": @(coldFirstDisplayMs),
		@"warmFirstDisplayMs": @(warmFirstDisplayMs),
		@"coldFirstPageDrawMs": @(coldFirstDrawMs),
		@"warmFirstPageDrawMs": @(warmFirstDrawMs),
		@"randomSeekSampleCount": @(sampleCount),
		@"randomSeekPages": pagesSampled,
		@"randomSeekPasses": passResults,
		@"sequentialDraw": MADLiveLatencyStats(scrollSamples),
		@"sequentialDrawSamplesMs": scrollSamples,
		@"memoryBeforeMB": @(memoryBefore),
		@"memoryAfterColdDisplayMB": @(memoryAfterCold),
		@"memoryAfterSeeksMB": @(memoryAfterSeeks),
		@"cacheDirectoryBytes": @(storageBytes),
		@"sourceActivity": @"offline benchmark; isolated proxy endpoint down (checked by host log)",
	};
	XCTAssertTrue([results writeToURL:[directory URLByAppendingPathComponent:@"bench-real-layout.plist"] atomically:YES]);
	NSLog(@"UX3 BENCH real layout: pages=%lu rows=%lu warmDisplay=%.1fms coldDisplay=%.1fms seeks=%@ scrollWorst=%.1fms mem=%.1fMB storage=%.1fMB",
		  (unsigned long)pages, (unsigned long)rows, warmFirstDisplayMs, coldFirstDisplayMs,
		  passResults[0][@"visibleDraw"], [[scrollSamples valueForKeyPath:@"@max.doubleValue"] doubleValue],
		  memoryAfterSeeks, (double)storageBytes / (1024.0 * 1024.0));
	[self liveCloseDocument:document];
}

- (void)testLiveEmployeesVariantLargePageCount {
	NSDictionary *config = [self liveWorkflowConfig];
	NSURL *directory = [self liveWorkflowDirectory];
	if (config == nil) {
		XCTSkip(@"Stage the private live fixture/config in MADUX3LiveEmployees first.");
	}
	NSURL *madURL = [directory URLByAppendingPathComponent:config[@"filename"] ?: @"Employees.mad"];
	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"open failed: %@", error);
	XCTAssertTrue([self liveSaveCredentialsForDocument:document config:config], @"could not seed isolated simulator credentials");
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	[viewer viewDidAppear:NO];
	[self runMainLoopFor:0.2];
	NSArray<NSError *> *errors = nil;
	MADOperationRefreshReload *first = [self liveRefreshDocument:document viewer:viewer timeout:240.0 errorsOut:&errors];
	XCTAssertTrue(first.isFinished);
	XCTAssertEqual(errors.count, (NSUInteger)0, @"refresh failed: %@", errors.firstObject);
	XCTAssertEqual(document.numberOfPages, (NSUInteger)9212, @"real layout pages changed before variant edit");
	XCTAssertEqual(document.currentResult.numberOfRows, [config[@"expectedRowCount"] unsignedIntegerValue]);

	// Disposable in-memory layout variant: mark the detail band Page Break After.
	// This is one of the supported report layout pagination rules and is never saved.
	RptqDocumentSection *detailSection = nil;
	for (RptqObject *object in [document.storeContext objectsForEntity:@"RptqDocumentSection"]) {
		if ([[object valueForKey:@"type"] integerValue] == 5) {
			detailSection = (RptqDocumentSection *)object;
			break;
		}
	}
	XCTAssertNotNil(detailSection, @"detail band not found");
	detailSection.wrappingStyle = 2; // RptqDocumentSectionWrappingStyleNewPageAfter
	XCTAssertFalse(document.isCurrentResultStaleForQueryChange);
	double memoryBefore = MADLivePhysFootprintMB();
	double start = MADLiveUptimeMs();
	document.reportFormatter.didRefresh = YES;
	[document formatContentChange];
	double elapsedMs = MADLiveUptimeMs() - start;
	NSUInteger pages = document.numberOfPages;
	double memoryAfter = MADLivePhysFootprintMB();
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	unsigned long long storageBytes = MADLiveDirectoryBytes(cacheDirectory);
	// Random near-end seeks on the completed variant layout.
	NSMutableArray<NSNumber *> *seekLayout = [NSMutableArray array];
	NSMutableArray<NSNumber *> *seekLookup = [NSMutableArray array];
	NSMutableArray<NSNumber *> *seekDraw = [NSMutableArray array];
	MADReportFormatter *formatter = document.reportFormatter;
	NSUInteger variantSamples = 60;
	uint64_t state = 0xA5A5ULL;
	for (NSUInteger i = 0; i < variantSamples; i++) {
		state = state * 6364136223846793005ULL + 1442695040888963407ULL;
		uint64_t r = state >> 33;
		NSUInteger pageIndex = (i % 2 == 0) ? (NSUInteger)(r % (uint64_t)pages)
			: (pages - MIN(pages / 10, pages) + (NSUInteger)(r % (uint64_t)MAX(MIN(pages / 10, pages), (NSUInteger)1)));
		if (pageIndex >= pages) pageIndex = pages - 1;
		if (i == 0) pageIndex = pages - 1;
		double t0 = MADLiveUptimeMs();
		NSEnumerator<__kindof MADSectionRepresentation *> *layout = [formatter layoutEnumerator:pageIndex];
		NSUInteger count = 0; for (__kindof MADSectionRepresentation *s in layout) { (void)s; count++; }
		double layoutMs = MADLiveUptimeMs() - t0;
		XCTAssertGreaterThan(count, (NSUInteger)0);
		t0 = MADLiveUptimeMs();
		MADPageViewAttributes *attrs = [[MADPageViewAttributes alloc] initWithCurrentPage:pageIndex + 1 total:pages size:document.paperSize];
		MADDocumentPageController *controller = [MADDocumentPageController newDocumentPageController:document pageAttributes:attrs];
		controller.delegate = (id)viewer;
		[controller loadViewIfNeeded];
		UIView *pageView = controller.documentView;
		double lookupMs = MADLiveUptimeMs() - t0;
		t0 = MADLiveUptimeMs();
		UIGraphicsBeginImageContextWithOptions(pageView.bounds.size, YES, 1.0);
		[[UIColor whiteColor] setFill];
		CGContextFillRect(UIGraphicsGetCurrentContext(), pageView.bounds);
		[(MADReportPageView *)pageView drawRect:pageView.bounds];
		UIGraphicsEndImageContext();
		double drawMs = MADLiveUptimeMs() - t0;
		XCTAssertNil(((MADReportPageView *)pageView).renderError);
		[seekLayout addObject:@(layoutMs)];
		[seekLookup addObject:@(lookupMs)];
		[seekDraw addObject:@(drawMs)];
	}
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"rows": @(document.currentResult.numberOfRows),
		@"pagesAchieved": @(pages),
		@"targetPages": @200000,
		@"formatElapsedMs": @(elapsedMs),
		@"memoryBeforeMB": @(memoryBefore),
		@"memoryAfterMB": @(memoryAfter),
		@"cacheDirectoryBytes": @(storageBytes),
		@"seekSampleCount": @(variantSamples),
		@"seekLayoutLookup": MADLiveLatencyStats(seekLayout),
		@"seekControllerLookup": MADLiveLatencyStats(seekLookup),
		@"seekVisibleDraw": MADLiveLatencyStats(seekDraw),
		@"sourceActivity": @"refresh before variant used isolated proxy; variant formatting and seeks are offline",
	};
	XCTAssertTrue([results writeToURL:[directory URLByAppendingPathComponent:@"bench-large-variant.plist"] atomically:YES]);
	NSLog(@"UX3 BENCH large variant: rows=%lu pages=%lu target=200000 elapsed=%.1fms memBefore=%.1fMB memAfter=%.1fMB storage=%.1fMB",
		  (unsigned long)document.currentResult.numberOfRows, (unsigned long)pages, elapsedMs,
		  memoryBefore, memoryAfter, (double)storageBytes / (1024.0 * 1024.0));
	XCTAssertGreaterThanOrEqual(pages, (NSUInteger)200000,
							   @"disposable variant did not reach 200,000 actual pages");
	[self liveRemoveCredentialsForDocument:document];
	// Deliberately do not close/save: the variant layout is disposable and in-memory only.
}


#pragma mark - Final acceptance operation ownership

- (void)runOffMainAndWaitForDispatch:(dispatch_block_t)block {
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		block();
		dispatch_semaphore_signal(done);
	});
	long timedOut = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
	XCTAssertEqual(timedOut, 0L, @"background fixture did not return");
}

- (NSError *)acceptanceRefreshFailure {
	return [NSError errorWithDomain:@"MADTest" code:77 userInfo:@{
		NSLocalizedDescriptionKey: @"Acceptance failure",
		NSLocalizedFailureReasonErrorKey: @"Synthetic failure reason"
	}];
}

- (MADViewerController *)acceptanceViewerWithDocument:(MADocument *)document
												  label:(MADRecordingLabelStatus **)outLabel {
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	MADRecordingLabelStatus *label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	viewer.labelStatus = label;
	if (outLabel) *outLabel = label;
	return viewer;
}

- (void)testQueuedFinishAndDisplayActiveRejectedAfterNewOwnership {
	MADocument *document = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-a.mad"]]];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADRecordingLabelStatus *label = nil;
	MADViewerController *viewer = [self acceptanceViewerWithDocument:document label:&label];
	MADOperationRefreshReload *opA = [[MADOperationRefreshReload alloc] initWithDocument:document viewController:viewer databaseConnection:nil];
	MADOperationRefreshReload *opB = [[MADOperationRefreshReload alloc] initWithDocument:document viewController:viewer databaseConnection:nil];
	MADPageSlider *slider = (MADPageSlider *)viewer.pageSlider;
	slider.numberOfPages = 50;
	[viewer setDisplayInactive];
	viewer.activeRefreshOperation = opA;
	[label clearErrorStatus];
	[label updateRecordsReadStatusWithNumberOfRecordsRead:@11];
	NSString *before = [label.attributedText.string copy];

	[self runOffMainAndWaitForDispatch:^{
		[viewer operationDidFinish:opA errors:@[[self acceptanceRefreshFailure]]];
	}];
	viewer.activeRefreshOperation = opB;
	[self runMainLoopFor:0.05];

	XCTAssertEqual(viewer.activeRefreshOperation, opB);
	XCTAssertNil(viewer.lastFinishedRefreshOperation, @"a superseded finish became the terminal grace owner");
	XCTAssertFalse(label.isDisplayingErrorStatus, @"a superseded operation displayed an obsolete error");
	XCTAssertEqualObjects(label.attributedText.string, before, @"a superseded finish replaced the label");
	XCTAssertEqual(slider.numberOfPages, (NSUInteger)50, @"a superseded finish replaced the page count");
	XCTAssertTrue([[viewer valueForKey:@"refreshing"] boolValue], @"a superseded finish cleared a replacement refreshing state");
	XCTAssertFalse(slider.isEnabled, @"a superseded finish re-enabled controls for a replacement operation");

	[self runOffMainAndWaitForDispatch:^{
		[viewer operation:opA setDisplayActive:YES];
	}];
	[self runMainLoopFor:0.05];
	XCTAssertTrue([[viewer valueForKey:@"refreshing"] boolValue], @"a stale setDisplayActive cleared refreshing");
	XCTAssertFalse(slider.isEnabled, @"a stale setDisplayActive enabled replacement controls");
	XCTAssertEqualObjects(label.attributedText.string, before);

	// A current operation's setDisplayActive still applies on main.
	[viewer operation:opB setDisplayActive:YES];
	XCTAssertFalse([[viewer valueForKey:@"refreshing"] boolValue]);
	[viewer cancelActiveRefresh];
}

- (void)testQueuedRefreshErrorRejectedAfterOwnershipOrDocumentChange {
	MADocument *docA = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-error-a.mad"]]];
	[docA.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADocument *docB = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-error-b.mad"]]];
	[docB.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADRecordingLabelStatus *label = nil;
	MADViewerController *viewer = [self acceptanceViewerWithDocument:docA label:&label];
	MADOperationRefreshReload *opA = [[MADOperationRefreshReload alloc] initWithDocument:docA viewController:viewer databaseConnection:nil];
	MADOperationRefreshReload *opB = [[MADOperationRefreshReload alloc] initWithDocument:docA viewController:viewer databaseConnection:nil];
	NSError *failure = [self acceptanceRefreshFailure];

	viewer.activeRefreshOperation = opA;
	[label clearErrorStatus];
	[label updateRecordsReadStatusWithNumberOfRecordsRead:@21];
	NSString *before = [label.attributedText.string copy];
	[self runOffMainAndWaitForDispatch:^{
		[viewer operationDidFinish:opA errors:@[failure]];
	}];
	viewer.activeRefreshOperation = opB;
	[self runMainLoopFor:0.05];
	XCTAssertFalse(label.isDisplayingErrorStatus);
	XCTAssertEqualObjects(label.attributedText.string, before);
	XCTAssertNil(viewer.presentedViewController);

	// A refreshed ownership change after the error was queued but before a
	// document switch: neither the old error nor the old render-error alert may land.
	viewer.activeRefreshOperation = opA;
	[self runOffMainAndWaitForDispatch:^{
		[viewer operationDidFinish:opA errors:@[failure]];
	}];
	[viewer setDocument:docB];
	[self runMainLoopFor:0.05];
	XCTAssertFalse(label.isDisplayingErrorStatus);
	XCTAssertNil(viewer.presentedViewController);
	XCTAssertNil(viewer.activeRefreshOperation);
	XCTAssertNil(viewer.lastFinishedRefreshOperation);

	// Render-failure alerts dispatch again on main after the label update.  Changing
	// ownership before that block runs must cancel the alert.
	NSError *render = [NSError errorWithDomain:MADReportRenderErrorDomain
										   code:MADReportRenderErrorPageBuildFailed
									   userInfo:@{ NSLocalizedDescriptionKey: @"Stale render failure" }];
	viewer.activeRefreshOperation = opA;
	[viewer operationDidFinish:opA errors:@[render]];
	viewer.activeRefreshOperation = opB;
	[self runMainLoopFor:0.1];
	XCTAssertNil(viewer.presentedViewController, @"a superseded operation presented an obsolete error alert");
	[viewer cancelActiveRefresh];
}

- (void)testQueuedProgressRejectedAfterCancellationOrSupersession {
	MADocument *document = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-progress.mad"]]];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADRecordingLabelStatus *label = nil;
	MADViewerController *viewer = [self acceptanceViewerWithDocument:document label:&label];
	MADOperationRefreshReload *opA = [[MADOperationRefreshReload alloc] initWithDocument:document viewController:viewer databaseConnection:nil];
	MADOperationRefreshReload *opB = [[MADOperationRefreshReload alloc] initWithDocument:document viewController:viewer databaseConnection:nil];
	MADPageSlider *slider = (MADPageSlider *)viewer.pageSlider;
	slider.numberOfPages = 7;
	viewer.activeRefreshOperation = opA;
	[label clearErrorStatus];
	[label updateRecordsReadStatusWithNumberOfRecordsRead:@42];
	NSUInteger historyBefore = label.displayHistory.count;
	NSString *before = [label.attributedText.string copy];
	NSNotification *pageNote = [NSNotification notificationWithName:@"MADTestFormatPage" object:nil
														  userInfo:@{ MTDatabaseNumberOfPagesFormattedKey: @99 }];

	[self runOffMainAndWaitForDispatch:^{
		[viewer operation:opA updateRecordsRead:999];
		[viewer operation:opA updatePages:123];
		[viewer operation:opA didFormatPage:pageNote];
		[viewer operationDidBeginFormatting:opA];
	}];
	[viewer cancelActiveRefresh];
	[self runMainLoopFor:0.05];
	XCTAssertEqual(slider.numberOfPages, (NSUInteger)7);
	XCTAssertFalse(label.isDisplayingErrorStatus);
	XCTAssertEqualObjects(label.attributedText.string, before);
	XCTAssertEqual(label.displayHistory.count, historyBefore, @"a cancelled operation's queued progress reached the label");

	// Supersession while formatting leaves the same queued status/page updates stale.
	viewer.activeRefreshOperation = opA;
	[self runOffMainAndWaitForDispatch:^{
		[viewer operation:opA updateRecordsRead:888];
		[viewer operation:opA updatePages:222];
	}];
	viewer.activeRefreshOperation = opB;
	[self runMainLoopFor:0.05];
	XCTAssertEqual(slider.numberOfPages, (NSUInteger)7);
	XCTAssertEqualObjects(label.attributedText.string, before);
	XCTAssertEqual(label.displayHistory.count, historyBefore);

	// Even before the finish callback clears ownership, a cancelled operation's
	// progress cannot mutate the UI.
	viewer.activeRefreshOperation = opA;
	[opA cancel];
	[viewer operation:opA updateRecordsRead:777];
	[viewer operation:opA updatePages:333];
	XCTAssertEqual(slider.numberOfPages, (NSUInteger)7);
	XCTAssertEqual(label.displayHistory.count, historyBefore);
	[viewer cancelActiveRefresh];
}

- (void)testTerminalGraceRejectedAcrossOperationFamilies {
	MADocument *document = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-families.mad"]]];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADRecordingLabelStatus *label = nil;
	MADViewerController *viewer = [self acceptanceViewerWithDocument:document label:&label];
	MADOperationRefreshReload *refreshA = [[MADOperationRefreshReload alloc] initWithDocument:document viewController:viewer databaseConnection:nil];
	MADOperationRefreshReload *refreshB = [[MADOperationRefreshReload alloc] initWithDocument:document viewController:viewer databaseConnection:nil];
	MADRefreshOperationReload *refreshChild = [[MADRefreshOperationReload alloc] initWithDocument:document viewController:viewer];
	refreshChild.groupOperation = refreshA;
	MADRefreshOperationReload *reloadA = [[MADRefreshOperationReload alloc] initWithDocument:document viewController:viewer];
	MADRefreshOperationReload *reloadB = [[MADRefreshOperationReload alloc] initWithDocument:document viewController:viewer];
	MADPageSlider *slider = (MADPageSlider *)viewer.pageSlider;

	// A completed refresh's terminal grace ends when a standalone reload owns the UI.
	viewer.activeRefreshOperation = refreshA;
	[viewer operationDidFinish:refreshA errors:@[]];
	XCTAssertEqual(viewer.lastFinishedRefreshOperation, refreshA);
	slider.numberOfPages = 9;
	viewer.activeReloadOperation = reloadB;
	[label clearErrorStatus];
	[label updateRecordsReadStatusWithNumberOfRecordsRead:@31];
	NSString *before = [label.attributedText.string copy];
	NSUInteger historyBefore = label.displayHistory.count;
	[viewer operation:refreshA updateRecordsRead:700];
	[viewer operation:refreshChild updatePages:44];
	[self runMainLoopFor:0.05];
	XCTAssertEqual(slider.numberOfPages, (NSUInteger)9, @"completed refresh replaced the reload's page count");
	XCTAssertEqual(label.displayHistory.count, historyBefore, @"completed refresh progress landed after reload took ownership");
	XCTAssertEqualObjects(label.attributedText.string, before);

	// A completed standalone reload's terminal grace ends when a refresh owns the UI.
	[viewer cancelActiveRefresh];
	viewer.activeReloadOperation = reloadA;
	[viewer operationDidFinish:reloadA errors:@[]];
	XCTAssertEqual(viewer.lastFinishedReloadOperation, reloadA);
	slider.numberOfPages = 11;
	viewer.activeRefreshOperation = refreshB;
	[label clearErrorStatus];
	[label updateRecordsReadStatusWithNumberOfRecordsRead:@32];
	before = [label.attributedText.string copy];
	historyBefore = label.displayHistory.count;
	[viewer operation:reloadA updateRecordsRead:800];
	[viewer operation:reloadA updatePages:55];
	[viewer operation:reloadA didFormatPage:[NSNotification notificationWithName:@"MADTestFormatPage" object:nil userInfo:@{ MTDatabaseNumberOfPagesFormattedKey: @98 }]];
	[self runMainLoopFor:0.05];
	XCTAssertEqual(slider.numberOfPages, (NSUInteger)11, @"completed reload replaced the refresh's page count");
	XCTAssertEqual(label.displayHistory.count, historyBefore, @"completed reload progress landed after refresh took ownership");
	XCTAssertEqualObjects(label.attributedText.string, before);
	[viewer cancelActiveRefresh];
}

- (void)testQueuedFinishReloadRejectedAfterOwnershipChangeOrDismissal {
	MADocument *document = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-finish.mad"]]];
	[document.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADRecordingLabelStatus *label = nil;
	MADViewerController *viewer = [self acceptanceViewerWithDocument:document label:&label];
	MADRefreshOperationReload *reloadA = [[MADRefreshOperationReload alloc] initWithDocument:document viewController:viewer];
	MADRefreshOperationReload *reloadB = [[MADRefreshOperationReload alloc] initWithDocument:document viewController:viewer];
	MADPageSlider *slider = (MADPageSlider *)viewer.pageSlider;
	slider.numberOfPages = 12;
	viewer.activeReloadOperation = reloadA;

	[self runOffMainAndWaitForDispatch:^{
		[viewer operation:reloadA finishReload:document];
	}];
	viewer.activeReloadOperation = reloadB;
	[self runMainLoopFor:0.05];
	XCTAssertNil(viewer.printPageRendererReport, @"a superseded reload installed a page controller");
	XCTAssertEqual(viewer.viewControllers.count, (NSUInteger)0);
	XCTAssertEqual(viewer.activeReloadOperation, reloadB);
	XCTAssertNil(viewer.lastFinishedReloadOperation);

	MADocument *otherDocument = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-other.mad"]]];
	viewer.activeReloadOperation = reloadA;
	[viewer operation:reloadA finishReload:otherDocument];
	XCTAssertNil(viewer.printPageRendererReport, @"a reload for a different document installed a page controller");
	[viewer cancelActiveRefresh];

	// Dismissal before queued completion work executes clears ownership and prevents
	// the old operation from replacing the visible page or status.
	MADocument *doc2 = [[MADocument alloc] initWithFileURL:
		[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-dismiss.mad"]]];
	[doc2.storeContext insertObjectForEntity:@"RptqDocument" identifier:1];
	MADRecordingLabelStatus *label2 = nil;
	MADViewerController *viewer2 = [self acceptanceViewerWithDocument:doc2 label:&label2];
	MADTestHostController *parent = [[MADTestHostController alloc] init];
	[parent loadViewIfNeeded];
	[parent addChildViewController:viewer2];
	viewer2.view.frame = parent.view.bounds;
	[parent.view addSubview:viewer2.view];
	[viewer2 didMoveToParentViewController:parent];
	MADOperationRefreshReload *opA = [[MADOperationRefreshReload alloc] initWithDocument:doc2 viewController:viewer2 databaseConnection:nil];
	MADPageSlider *slider2 = (MADPageSlider *)viewer2.pageSlider;
	slider2.numberOfPages = 33;
	viewer2.activeRefreshOperation = opA;
	[label2 clearErrorStatus];
	[label2 updateRecordsReadStatusWithNumberOfRecordsRead:@41];
	NSString *before2 = [label2.attributedText.string copy];
	[self runOffMainAndWaitForDispatch:^{
		[viewer2 operationDidFinish:opA errors:@[]];
	}];
	[viewer2 willMoveToParentViewController:nil];
	[viewer2 viewDidDisappear:NO];
	[viewer2 removeFromParentViewController];
	[self runMainLoopFor:0.05];
	XCTAssertNil(viewer2.activeRefreshOperation);
	XCTAssertNil(viewer2.lastFinishedRefreshOperation);
	XCTAssertEqual(slider2.numberOfPages, (NSUInteger)33, @"dismissal ignored queued completion replaced page count");
	XCTAssertEqualObjects(label2.attributedText.string, before2, @"dismissal ignored queued completion replaced status");
}


#pragma mark - Final acceptance completedSuccessfully

- (MADOperationRefreshReload *)acceptanceRefreshWithDocument:(MADTestReloadDocument *)document
													   viewer:(MADRecordingStatusViewController *)viewer {
	return [[MADOperationRefreshReload alloc] initWithDocument:document
												viewController:viewer
											databaseConnection:nil];
}

- (MADTestRefreshReloadDocument *)acceptanceRefreshDocumentWithPages:(NSUInteger)pages results:(NSUInteger)results {
	MADTestRefreshReloadDocument *document = [[MADTestRefreshReloadDocument alloc]
		initWithFileURL:[NSURL fileURLWithPath:
			[NSTemporaryDirectory() stringByAppendingPathComponent:
				[NSString stringWithFormat:@"refresh-completion-%@.mad", NSUUID.UUID.UUIDString]]]];
	document.testNumberOfPages = pages;
	document.testNumberOfResults = results;
	return document;
}

- (void)testCompletedSuccessfullyIsYesOnlyAfterSuccessfulRefresh {
	MADTestRefreshReloadDocument *document = [self acceptanceRefreshDocumentWithPages:3 results:12];
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADOperationRefreshReload *operation = [self acceptanceRefreshWithDocument:document viewer:viewer];

	Class initMainClass = NSClassFromString(@"MADOperationRefreshInitializeMainDataTable");
	Class initClass = NSClassFromString(@"MADOperationRefreshInitialize");
	Class refreshClass = NSClassFromString(@"MADOperationRefresh");
	Method initMainMethod = class_getInstanceMethod(initMainClass, @selector(execute));
	Method initMethod = class_getInstanceMethod(initClass, @selector(execute));
	Method refreshMethod = class_getInstanceMethod(refreshClass, @selector(execute));
	IMP origInitMain = method_setImplementation(initMainMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origInit = method_setImplementation(initMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origRefresh = method_setImplementation(refreshMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	@try {
		MADOperationQueue *queue = [[MADOperationQueue alloc] init];
		queue.maxConcurrentOperationCount = 1;
		[queue addOperation:operation];
		[self waitForOperation:operation timeout:10.0];
		[self runMainLoopFor:0.2];
		XCTAssertTrue(operation.isFinished);
		XCTAssertEqual(operation.errors.count, (NSUInteger)0);
		XCTAssertTrue(operation.completedSuccessfully,
					  @"successful refresh did not report completedSuccessfully");
	} @finally {
		method_setImplementation(initMainMethod, origInitMain);
		method_setImplementation(initMethod, origInit);
		method_setImplementation(refreshMethod, origRefresh);
	}
}

- (void)testCompletedSuccessfullyIsNoOnRefreshError {
	MADTestRefreshReloadDocument *document = [self acceptanceRefreshDocumentWithPages:3 results:0];
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADOperationRefreshReload *operation = [self acceptanceRefreshWithDocument:document viewer:viewer];
	NSError *failure = [self acceptanceRefreshFailure];

	Class initMainClass = NSClassFromString(@"MADOperationRefreshInitializeMainDataTable");
	Class initClass = NSClassFromString(@"MADOperationRefreshInitialize");
	Class refreshClass = NSClassFromString(@"MADOperationRefresh");
	Method initMainMethod = class_getInstanceMethod(initMainClass, @selector(execute));
	Method initMethod = class_getInstanceMethod(initClass, @selector(execute));
	Method refreshMethod = class_getInstanceMethod(refreshClass, @selector(execute));
	IMP origInitMain = method_setImplementation(initMainMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origInit = method_setImplementation(initMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origRefresh = method_setImplementation(refreshMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finishWithError:failure];
	}));
	@try {
		MADOperationQueue *queue = [[MADOperationQueue alloc] init];
		queue.maxConcurrentOperationCount = 1;
		[queue addOperation:operation];
		[self waitForOperation:operation timeout:10.0];
		[self runMainLoopFor:0.2];
		XCTAssertTrue(operation.isFinished);
		XCTAssertGreaterThan(operation.errors.count, (NSUInteger)0);
		XCTAssertFalse(operation.completedSuccessfully,
					   @"failed refresh reported completedSuccessfully");
	} @finally {
		method_setImplementation(initMainMethod, origInitMain);
		method_setImplementation(initMethod, origInit);
		method_setImplementation(refreshMethod, origRefresh);
	}
}

- (void)testCompletedSuccessfullyIsNoOnCancellation {
	MADTestRefreshReloadDocument *document = [self acceptanceRefreshDocumentWithPages:3 results:0];
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADOperationRefreshReload *operation = [self acceptanceRefreshWithDocument:document viewer:viewer];
	dispatch_semaphore_t release = dispatch_semaphore_create(0);
	__block BOOL enteredRefresh = NO;

	Class initMainClass = NSClassFromString(@"MADOperationRefreshInitializeMainDataTable");
	Class initClass = NSClassFromString(@"MADOperationRefreshInitialize");
	Class refreshClass = NSClassFromString(@"MADOperationRefresh");
	Method initMainMethod = class_getInstanceMethod(initMainClass, @selector(execute));
	Method initMethod = class_getInstanceMethod(initClass, @selector(execute));
	Method refreshMethod = class_getInstanceMethod(refreshClass, @selector(execute));
	IMP origInitMain = method_setImplementation(initMainMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origInit = method_setImplementation(initMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origRefresh = method_setImplementation(refreshMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		enteredRefresh = YES;
		dispatch_semaphore_wait(release, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
		[op finish];
	}));
	@try {
		MADOperationQueue *queue = [[MADOperationQueue alloc] init];
		queue.maxConcurrentOperationCount = 1;
		[queue addOperation:operation];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
		while (!enteredRefresh && deadline.timeIntervalSinceNow > 0) {
			[self runMainLoopFor:0.01];
		}
		XCTAssertTrue(enteredRefresh, @"refresh did not enter the gated stage");
		[operation cancel];
		dispatch_semaphore_signal(release);
		[self waitForOperation:operation timeout:10.0];
		[self runMainLoopFor:0.2];
		XCTAssertTrue(operation.isFinished);
		XCTAssertTrue(operation.isCancelled);
		XCTAssertFalse(operation.completedSuccessfully,
					   @"cancelled refresh reported completedSuccessfully");
	} @finally {
		dispatch_semaphore_signal(release);
		method_setImplementation(initMainMethod, origInitMain);
		method_setImplementation(initMethod, origInit);
		method_setImplementation(refreshMethod, origRefresh);
	}
}


- (void)testCompletedSuccessfullyIsNoOnReloadError {
	MADTestRefreshReloadDocument *document = [self acceptanceRefreshDocumentWithPages:3 results:0];
	MADRecordingStatusViewController *viewer = [[MADRecordingStatusViewController alloc] init];
	viewer.label = [[MADRecordingLabelStatus alloc] initWithFrame:CGRectMake(0, 0, 230, 44)];
	MADOperationRefreshReload *operation = [self acceptanceRefreshWithDocument:document viewer:viewer];
	NSError *reloadFailure = [NSError errorWithDomain:@"MADTestReload" code:91 userInfo:@{
		NSLocalizedDescriptionKey: @"Synthetic layout failure"
	}];
	Class initMainClass = NSClassFromString(@"MADOperationRefreshInitializeMainDataTable");
	Class initClass = NSClassFromString(@"MADOperationRefreshInitialize");
	Class refreshClass = NSClassFromString(@"MADOperationRefresh");
	Class reloadClass = NSClassFromString(@"MADRefreshOperationReload");
	Method initMainMethod = class_getInstanceMethod(initMainClass, @selector(execute));
	Method initMethod = class_getInstanceMethod(initClass, @selector(execute));
	Method refreshMethod = class_getInstanceMethod(refreshClass, @selector(execute));
	Method reloadMethod = class_getInstanceMethod(reloadClass, @selector(execute));
	IMP origInitMain = method_setImplementation(initMainMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origInit = method_setImplementation(initMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origRefresh = method_setImplementation(refreshMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finish];
	}));
	IMP origReload = method_setImplementation(reloadMethod, imp_implementationWithBlock(^(MADOperation *op, SEL __unused cmd) {
		[op finishWithError:reloadFailure];
	}));
	@try {
		MADOperationQueue *queue = [[MADOperationQueue alloc] init];
		queue.maxConcurrentOperationCount = 1;
		[queue addOperation:operation];
		[self waitForOperation:operation timeout:10.0];
		[self runMainLoopFor:0.2];
		XCTAssertTrue(operation.isFinished);
		XCTAssertGreaterThan(operation.errors.count, (NSUInteger)0);
		XCTAssertFalse(operation.completedSuccessfully,
					   @"reload error reported completedSuccessfully");
	} @finally {
		method_setImplementation(initMainMethod, origInitMain);
		method_setImplementation(initMethod, origInit);
		method_setImplementation(refreshMethod, origRefresh);
		method_setImplementation(reloadMethod, origReload);
	}
}


/// Stage 3E.3B synthetic ordinary-report paging benchmark reusing the UX.3
/// indexed layout lookup, page-controller lookup, visible draw and visible
/// settlement instrumentation.  Skipped unless MAD_3E3B_UX3_SAMPLE names a
/// synthetic document staged in the app-group Documents directory.  The test
/// publishes the verified cache itself from the stable app-group SQLite source.
- (void)testStage3E3BSyntheticPagingAndVisibleSettlementBenchmark {
	NSString *sample = NSProcessInfo.processInfo.environment[@"MAD_3E3B_UX3_SAMPLE"];
	if (sample.length == 0) {
		XCTSkip(@"Set MAD_3E3B_UX3_SAMPLE to a staged synthetic sample name.");
	}
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES attributes:nil error:NULL];
	NSURL *madURL = [directory URLByAppendingPathComponent:[sample stringByAppendingPathExtension:@"mad"]];
	if (![[NSFileManager defaultManager] fileExistsAtPath:madURL.path]) {
		XCTSkip(@"Stage the synthetic document in the app-group Documents/MADUX3LiveEmployees directory.");
	}
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	MADAggregateDiagnosticsReset();
	NSMutableDictionary<NSString *, NSString *> *diagSummaries = [NSMutableDictionary dictionary];
#endif
	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"open failed: %@", error);
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
	UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
									: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
	window.frame = CGRectMake(0, 0, 402, 874);
	window.rootViewController = viewer;
	[viewer loadViewIfNeeded];
	[window makeKeyAndVisible];
	[self runMainLoopFor:0.25];
	if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
		[viewer viewDidAppear:NO];
	}
	NSArray<NSError *> *errors = nil;
	MADOperationRefreshReload *refresh = [self liveRefreshDocument:document viewer:viewer
															timeout:240.0 errorsOut:&errors];
	XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully,
				  @"refresh failed: %@", errors);
	XCTAssertEqual(errors.count, (NSUInteger)0);
	XCTAssertTrue(document.resultVerified, @"result not verified after refresh");
	[self liveWaitForPages:viewer timeout:180.0];
	NSUInteger rows = document.currentResult.numberOfRows;
	NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
	XCTAssertGreaterThan(rows, (NSUInteger)100000);
	XCTAssertGreaterThan(pages, (NSUInteger)1000);
	NSLog(@"UX3 SYNTHETIC phase refresh-done rows=%lu pages=%lu", (unsigned long)rows, (unsigned long)pages);
	XCTAssertFalse(viewer.labelStatus.isDisplayingErrorStatus,
				   @"benchmark viewer error: %@", viewer.labelStatus.attributedText.string);
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	diagSummaries[@"refresh"] = MADAggregateDiagTake(@"ios-large-refresh");
	NSLog(@"UX3 DIAG %@", diagSummaries[@"refresh"]);
#endif

	// Indexed page-layout lookup, controller/view lookup and visible bitmap draw.
	MADReportFormatter *formatter = document.reportFormatter;
	NSUInteger sampleCount = 20;
	NSMutableArray<NSNumber *> *pagesSampled = [NSMutableArray arrayWithCapacity:sampleCount];
	uint64_t state = 0x555833ULL;
	for (NSUInteger i = 0; i < sampleCount; i++) {
		state = state * 6364136223846793005ULL + 1442695040888963407ULL;
		uint64_t r = state >> 33;
		NSUInteger pageIndex;
		if (i % 2 == 0) pageIndex = (NSUInteger)(r % (uint64_t)pages);
		else {
			NSUInteger tailStart = pages > 10 ? pages - pages / 10 : 0;
			pageIndex = tailStart + (NSUInteger)(r % (uint64_t)MAX(pages - tailStart, (NSUInteger)1));
			if (pageIndex >= pages) pageIndex = pages - 1;
		}
		[pagesSampled addObject:@(pageIndex)];
	}
	if (pages > 0) [pagesSampled replaceObjectAtIndex:0 withObject:@(pages - 1)];
	NSMutableArray<NSDictionary *> *passResults = [NSMutableArray array];
	for (NSUInteger pass = 0; pass < 2; pass++) {
		NSLog(@"UX3 SYNTHETIC phase layout-pass %lu", (unsigned long)pass);
		NSMutableArray<NSNumber *> *layoutLookupSamples = [NSMutableArray arrayWithCapacity:sampleCount];
		NSMutableArray<NSNumber *> *controllerLookupSamples = [NSMutableArray arrayWithCapacity:sampleCount];
		NSMutableArray<NSNumber *> *drawSamples = [NSMutableArray arrayWithCapacity:sampleCount];
		for (NSNumber *number in pagesSampled) {
			NSUInteger pageIndex = number.unsignedIntegerValue;
			double t0 = MADLiveUptimeMs();
			NSEnumerator<__kindof MADSectionRepresentation *> *pageLayout = [formatter layoutEnumerator:pageIndex];
			NSUInteger sectionCount = 0;
			for (__kindof MADSectionRepresentation *section in pageLayout) { (void)section; sectionCount++; }
			double layoutMs = MADLiveUptimeMs() - t0;
			XCTAssertGreaterThan(sectionCount, (NSUInteger)0);
			t0 = MADLiveUptimeMs();
			MADPageViewAttributes *attributes = [[MADPageViewAttributes alloc]
				initWithCurrentPage:pageIndex + 1 total:pages size:document.paperSize];
			MADDocumentPageController *controller = [MADDocumentPageController
				newDocumentPageController:document pageAttributes:attributes];
			controller.delegate = (id)viewer;
			[controller loadViewIfNeeded];
			UIView *pageView = controller.documentView;
			double lookupMs = MADLiveUptimeMs() - t0;
			XCTAssertNotNil(pageView);
			t0 = MADLiveUptimeMs();
			UIGraphicsBeginImageContextWithOptions(pageView.bounds.size, YES, 1.0);
			[[UIColor whiteColor] setFill];
			CGContextFillRect(UIGraphicsGetCurrentContext(), pageView.bounds);
			[(MADReportPageView *)pageView drawRect:pageView.bounds];
			UIGraphicsEndImageContext();
			double drawMs = MADLiveUptimeMs() - t0;
			XCTAssertNil(((MADReportPageView *)pageView).renderError);
			[layoutLookupSamples addObject:@(layoutMs)];
			[controllerLookupSamples addObject:@(lookupMs)];
			[drawSamples addObject:@(drawMs)];
		}
		[passResults addObject:@{
			@"pass": @(pass),
			@"layoutLookup": MADLiveLatencyStats(layoutLookupSamples),
			@"controllerLookup": MADLiveLatencyStats(controllerLookupSamples),
			@"visibleDraw": MADLiveLatencyStats(drawSamples),
		}];
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
		NSString *diagKey = [NSString stringWithFormat:@"layoutPass%lu", (unsigned long)pass];
		diagSummaries[diagKey] = MADAggregateDiagTake(diagKey);
		NSLog(@"UX3 DIAG %@", diagSummaries[diagKey]);
#endif
	}
	NSLog(@"UX3 SYNTHETIC phase layout-passes-done");
	// Sequential 10-page draw near the middle.
	NSMutableArray<NSNumber *> *sequentialSamples = [NSMutableArray arrayWithCapacity:10];
	NSUInteger scrollStart = pages > 60 ? pages / 2 : 0;
	for (NSUInteger offset = 0; offset < 10 && scrollStart + offset < pages; offset++) {
		NSUInteger pageIndex = scrollStart + offset;
		MADPageViewAttributes *attributes = [[MADPageViewAttributes alloc]
			initWithCurrentPage:pageIndex + 1 total:pages size:document.paperSize];
		MADDocumentPageController *controller = [MADDocumentPageController
			newDocumentPageController:document pageAttributes:attributes];
		controller.delegate = (id)viewer;
		[controller loadViewIfNeeded];
		UIView *pageView = controller.documentView;
		double t0 = MADLiveUptimeMs();
		UIGraphicsBeginImageContextWithOptions(pageView.bounds.size, YES, 1.0);
		[[UIColor whiteColor] setFill];
		CGContextFillRect(UIGraphicsGetCurrentContext(), pageView.bounds);
		[(MADReportPageView *)pageView drawRect:pageView.bounds];
		UIGraphicsEndImageContext();
		[sequentialSamples addObject:@(MADLiveUptimeMs() - t0)];
	}
	NSLog(@"UX3 SYNTHETIC phase sequential-done");
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	diagSummaries[@"sequential"] = MADAggregateDiagTake(@"ios-large-sequential");
	NSLog(@"UX3 DIAG %@", diagSummaries[@"sequential"]);
#endif
	// Visible page navigation settlement through the real viewer window.
	NSMutableArray<NSNumber *> *settlementSamples = [NSMutableArray arrayWithCapacity:10];
	NSUInteger settlementCorrect = 0;
	NSUInteger settlementFailures = 0;
	Method originalMove = class_getInstanceMethod([MADViewerController class], @selector(moveToPageAtIndex:));
	Method replacementMove = class_getInstanceMethod([MADViewerController class], @selector(madbench_moveToPageAtIndex:));
	Method originalDraw = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
	Method replacementDraw = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
	BOOL moveSwizzled = NO, drawSwizzled = NO;
	if (originalMove != NULL && replacementMove != NULL) {
		method_exchangeImplementations(originalMove, replacementMove);
		moveSwizzled = YES;
	}
	if (originalDraw != NULL && replacementDraw != NULL) {
		method_exchangeImplementations(originalDraw, replacementDraw);
		drawSwizzled = YES;
	}
	@try {
		id slider = viewer.pageSlider;
		id track = [slider valueForKey:@"slider"];
		uint64_t settleState = 0xC0FFEEULL;
		for (NSUInteger i = 0; i < 10; i++) {
			settleState = settleState * 6364136223846793005ULL + 1442695040888963407ULL;
			NSUInteger pageIndex = (NSUInteger)((settleState >> 33) % (uint64_t)pages);
			if (i == 9) pageIndex = pages - 1;
			MADBenchResetVisibilityRecorders();
			double inputMs = MADLiveUptimeMs();
			[track setValue:@((float)pageIndex) forKey:@"value"];
			[track sendActionsForControlEvents:UIControlEventValueChanged];
			[track sendActionsForControlEvents:UIControlEventTouchUpInside];
			NSDictionary *stateDict = [self liveFinalStateDictionaryForViewer:viewer
																   finalIndex:pageIndex
																		pages:pages
																 finalInputMs:inputMs];
			BOOL correct = [stateDict[@"finalPageCorrect"] boolValue];
			double settlement = [stateDict[@"settlementLatencyMs"] doubleValue];
			if (correct && settlement >= 0.0) {
				settlementCorrect++;
				[settlementSamples addObject:@(settlement)];
			} else {
				settlementFailures++;
			}
		}
	} @finally {
		if (drawSwizzled) method_exchangeImplementations(replacementDraw, originalDraw);
		if (moveSwizzled) method_exchangeImplementations(replacementMove, originalMove);
		MADBenchClearVisibilityRecorders();
	}
	NSLog(@"UX3 SYNTHETIC phase settlement-done correct=%lu failures=%lu", (unsigned long)settlementCorrect, (unsigned long)settlementFailures);
	XCTAssertEqual(settlementFailures, (NSUInteger)0, @"visible page navigation did not settle correctly");
	XCTAssertEqual(settlementCorrect, (NSUInteger)10);
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	diagSummaries[@"settlement"] = MADAggregateDiagTake(@"ios-large-settlement");
	NSLog(@"UX3 DIAG %@", diagSummaries[@"settlement"]);
#endif

	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B_UX3_TAG"] ?: @"run";
	NSMutableDictionary *results = [@{
		@"platform": @"iOS Simulator (not physical device)",
		@"simulatorDevice": NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"unknown",
		@"tag": tag,
		@"rows": @(rows),
		@"pages": @(pages),
		@"randomSeekSampleCount": @(sampleCount),
		@"randomSeekPasses": passResults,
		@"sequentialDraw": MADLiveLatencyStats(sequentialSamples),
		@"sequentialDrawSamplesMs": sequentialSamples,
		@"visibleSettlement": @{
			@"samples": @(10),
			@"correct": @(settlementCorrect),
			@"failures": @(settlementFailures),
			@"latency": MADLiveLatencyStats(settlementSamples),
			@"samplesMs": settlementSamples,
		},
		@"sourceActivity": @"synthetic refresh published verified cache; page measurement reads cache only",
		@"memoryMB": @(MADLivePhysFootprintMB()),
	} mutableCopy];
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	results[@"diagnostics"] = [diagSummaries copy];
#endif
	NSURL *outputURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3-synthetic-%@.plist", tag]];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3 SYNTHETIC %@: rows=%lu pages=%lu settlement=%@ output=%@",
		  tag, (unsigned long)rows, (unsigned long)pages,
		  MADLiveLatencyStats(settlementSamples), outputURL.path);
	window.hidden = YES;
	[self liveCloseDocument:document];
}


#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	#define MAD_UXB1_TAKE_DIAG(tag) MADAggregateDiagTake(tag)
#else
	#define MAD_UXB1_TAKE_DIAG(tag) nil
#endif

- (NSDictionary *)uxb1DrawPageIndex:(NSUInteger)pageIndex
						   category:(NSString *)category
							 phase:(NSString *)phase
						  renderer:(MADPrintPageRenderer *)renderer
						  document:(MADocument *)document {
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	MADAggregateDiagnosticsReset();
#endif
	CGRect pageRect = CGRectMake(0.0, 0.0, document.paperSize.width, document.paperSize.height);
	NSError *drawError = nil;
	double t0 = MADLiveUptimeMs();
	UIGraphicsBeginImageContextWithOptions(pageRect.size, YES, 1.0);
	[[UIColor whiteColor] setFill];
	CGContextFillRect(UIGraphicsGetCurrentContext(), pageRect);
	BOOL drew = [renderer drawPageAtIndex:(NSInteger)pageIndex inRect:pageRect error:&drawError];
	UIGraphicsEndImageContext();
	double elapsedMs = MADLiveUptimeMs() - t0;
	MADReportPageRepresentation *page = [renderer.textRepresentation pageIndex:pageIndex];
	NSArray<NSDictionary *> *sections = MADUxB1PageSections(page);
	NSMutableDictionary *result = [@{
		@"pageIndex": @(pageIndex),
		@"category": category ?: @"",
		@"phase": phase ?: @"",
		@"drew": @(drew),
		@"latencyMs": @(elapsedMs),
		@"sectionCount": @(sections.count),
		@"sectionTypes": [sections valueForKey:@"type"] ?: @[],
		@"bodyIds": MADUxB1BodyIdTexts(sections),
		@"footerLines": MADUxB1FooterSummary(sections),
		@"pageRepresentationIdentity": page != nil ? [NSString stringWithFormat:@"%p", page] : @"",
		@"renderError": drawError.localizedDescription ?: @"",
	} mutableCopy];
	if ([[NSProcessInfo processInfo].environment[@"MAD_3E3B1_CAPTURE_SECTIONS"] isEqualToString:@"1"]) {
		result[@"sections"] = sections;
	}
	NSString *diag = MAD_UXB1_TAKE_DIAG(phase ?: @"page");
	if (diag != nil) result[@"diagnostics"] = diag;
	return [result copy];
}

- (void)testStage3E3B1AggregateControlsAndPageOrder {
	NSString *samplesParam = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_CONTROL_SAMPLES"];
	if (samplesParam.length == 0) {
		XCTSkip(@"Set MAD_3E3B1_CONTROL_SAMPLES to staged synthetic sample names.");
	}
	NSString *orderName = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_CONTROL_ORDER"] ?: @"final-first";
	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_CONTROL_TAG"] ?: orderName;
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	NSMutableDictionary *sampleResults = [NSMutableDictionary dictionary];
	for (NSString *sample in [samplesParam componentsSeparatedByString:@","]) {
		NSString *name = [sample stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
		if (name.length == 0) continue;
		NSURL *madURL = [directory URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"mad"]];
		if (![[NSFileManager defaultManager] fileExistsAtPath:madURL.path]) {
			XCTSkip(@"Stage the synthetic control document in the app-group Documents/MADUX3LiveEmployees directory.");
		}
		MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
		XCTAssertTrue([self liveOpenDocument:document], @"open %@ failed", name);
		MADViewerController *viewer = [MADViewerController newViewerController:document];
		UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
		UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
										: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
		window.frame = CGRectMake(0, 0, 402, 874);
		window.rootViewController = viewer;
		[viewer loadViewIfNeeded];
		[window makeKeyAndVisible];
		[self runMainLoopFor:0.25];
		if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
			[viewer viewDidAppear:NO];
		}
		NSArray<NSError *> *errors = nil;
		double refreshStartMs = MADLiveUptimeMs();
		MADOperationRefreshReload *refresh = [self liveRefreshDocument:document viewer:viewer
																timeout:240.0 errorsOut:&errors];
		double refreshDoneMs = MADLiveUptimeMs();
		XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"%@ refresh failed: %@", name, errors);
		XCTAssertEqual(errors.count, (NSUInteger)0);
		XCTAssertTrue(document.resultVerified, @"%@ result not verified", name);
		[self liveWaitForPages:viewer timeout:180.0];
		double pagesReadyMs = MADLiveUptimeMs();
		NSUInteger rows = document.currentResult.numberOfRows;
		NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertEqual(rows, (NSUInteger)331603, @"%@ rows", name);
		XCTAssertEqual(pages, (NSUInteger)7541, @"%@ pages", name);
		MADReportFormatter *formatter = document.reportFormatter;
		NSUInteger firstPage = 0, finalPage = pages > 0 ? pages - 1 : 0;
		NSUInteger penultimatePage = pages > 1 ? pages - 2 : finalPage;
		NSUInteger ordinaryPage = NSNotFound, groupEndingPage = NSNotFound;
		for (NSUInteger pageIndex = 0; pageIndex < pages; pageIndex++) {
			BOOL hasGroupFooter = NO, hasReportFooter = NO, hasBody = NO;
			for (__kindof MADSectionRepresentation *section in [formatter layoutEnumerator:pageIndex]) {
				if (section.sectionType == MADDocumentSectionTypeGroupFooter) hasGroupFooter = YES;
				if (section.sectionType == MADDocumentSectionTypeReportFooter) hasReportFooter = YES;
				if (section.sectionType == MADDocumentSectionTypeBody) hasBody = YES;
			}
			if (hasBody && !hasGroupFooter && !hasReportFooter && pageIndex != firstPage &&
				pageIndex != finalPage && ordinaryPage == NSNotFound) {
				ordinaryPage = pageIndex;
			}
			if (hasGroupFooter && !hasReportFooter && pageIndex != firstPage && pageIndex != finalPage &&
				groupEndingPage == NSNotFound) {
				groupEndingPage = pageIndex;
			}
		}
		XCTAssertNotEqual(ordinaryPage, NSNotFound, @"%@ ordinary page", name);
		XCTAssertNotEqual(groupEndingPage, NSNotFound, @"%@ group-ending page", name);
		NSArray<NSDictionary *> *finalFirst = @[
			@{ @"category": @"final", @"index": @(finalPage) },
			@{ @"category": @"ordinary", @"index": @(ordinaryPage) },
			@{ @"category": @"group-ending", @"index": @(groupEndingPage) },
			@{ @"category": @"penultimate", @"index": @(penultimatePage) },
			@{ @"category": @"first", @"index": @(firstPage) },
		];
		NSArray<NSDictionary *> *firstFirst = @[
			@{ @"category": @"first", @"index": @(firstPage) },
			@{ @"category": @"ordinary", @"index": @(ordinaryPage) },
			@{ @"category": @"group-ending", @"index": @(groupEndingPage) },
			@{ @"category": @"penultimate", @"index": @(penultimatePage) },
			@{ @"category": @"final", @"index": @(finalPage) },
		];
		NSArray<NSDictionary *> *order = [orderName isEqualToString:@"first-first"] ? firstFirst : finalFirst;
		MADPrintPageRenderer *renderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
		NSMutableArray<NSDictionary *> *draws = [NSMutableArray array];
		for (NSDictionary *spec in order) {
			[draws addObject:[self uxb1DrawPageIndex:[spec[@"index"] unsignedIntegerValue]
											category:spec[@"category"]
											   phase:[NSString stringWithFormat:@"%@-%@-first", orderName, spec[@"category"]]
											renderer:renderer
											document:document]];
		}
		[draws addObject:[self uxb1DrawPageIndex:finalPage
										category:@"final"
										   phase:[NSString stringWithFormat:@"%@-final-repeat", orderName]
										renderer:renderer
										document:document]];
		MADPrintPageRenderer *recreated = [[MADPrintPageRenderer alloc] initWithDataSource:document];
		[draws addObject:[self uxb1DrawPageIndex:finalPage
										category:@"final"
										   phase:[NSString stringWithFormat:@"%@-final-recreated-renderer", orderName]
										renderer:recreated
										document:document]];
		// Verify control/aggregate elements actually drew on the final page.
		NSDictionary *finalFirstDraw = nil;
		for (NSDictionary *draw in draws) {
			if ([draw[@"category"] isEqualToString:@"final"]) { finalFirstDraw = draw; break; }
		}
		XCTAssertNotNil(finalFirstDraw);
		NSArray<NSDictionary *> *finalGroupFooter = finalFirstDraw[@"footerLines"][@"GroupFooter"] ?: @[];
		NSArray<NSDictionary *> *finalReportFooter = finalFirstDraw[@"footerLines"][@"ReportFooter"] ?: @[];
		BOOL hasGroupAggregate = NO, hasReportAggregate = NO;
		BOOL hasGroupControl = NO, hasReportControl = NO;
		for (NSDictionary *line in finalGroupFooter) {
			if ([line[@"kind"] integerValue] == (NSInteger)MADPrintPageElementTypeAggregate) hasGroupAggregate = YES;
			if ([line[@"text"] isEqualToString:@"GROUP-CONTROL"]) hasGroupControl = YES;
		}
		for (NSDictionary *line in finalReportFooter) {
			if ([line[@"kind"] integerValue] == (NSInteger)MADPrintPageElementTypeAggregate) hasReportAggregate = YES;
			if ([line[@"text"] isEqualToString:@"REPORT-CONTROL"]) hasReportControl = YES;
		}
		if ([name containsString:@"both"] || [name containsString:@"group"]) {
			XCTAssertTrue(hasGroupAggregate, @"%@ group footer aggregate did not draw", name);
			XCTAssertFalse(hasGroupControl, @"%@ group footer must not draw the control", name);
		} else {
			XCTAssertFalse(hasGroupAggregate, @"%@ group footer must be the fixed control", name);
			XCTAssertTrue(hasGroupControl, @"%@ group footer control did not draw", name);
		}
		if ([name containsString:@"both"] || [name containsString:@"report"]) {
			XCTAssertTrue(hasReportAggregate, @"%@ report footer aggregate did not draw", name);
			XCTAssertFalse(hasReportControl, @"%@ report footer must not draw the control", name);
		} else {
			XCTAssertFalse(hasReportAggregate, @"%@ report footer must be the fixed control", name);
			XCTAssertTrue(hasReportControl, @"%@ report footer control did not draw", name);
		}
		NSMutableDictionary *sampleResult = [@{
			@"rows": @(rows),
			@"pages": @(pages),
			@"refreshMs": @(refreshDoneMs - refreshStartMs),
			@"pagesReadyMs": @(pagesReadyMs - refreshStartMs),
			@"categories": @{
				@"first": @(firstPage),
				@"ordinary": @(ordinaryPage),
				@"groupEnding": @(groupEndingPage),
				@"penultimate": @(penultimatePage),
				@"final": @(finalPage),
			},
			@"draws": draws,
		} mutableCopy];
		NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
		for (NSDictionary *draw in draws) {
			[targets addObject:@{ @"pageIndex": draw[@"pageIndex"], @"category": draw[@"category"],
				@"bodyIds": draw[@"bodyIds"], @"footerLines": draw[@"footerLines"] }];
		}
		sampleResult[@"targets"] = targets;
		sampleResults[name] = sampleResult;
		window.hidden = YES;
		[self liveCloseDocument:document];
	}
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"tag": tag,
		@"order": orderName,
		@"samples": sampleResults,
		@"sourceActivity": @"synthetic refresh published verified cache; control page draws read cache only",
		@"memoryMB": @(MADLivePhysFootprintMB()),
	};
	NSURL *outputURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3b1-controls-%@.plist", tag]];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3B1 CONTROLS %@ output=%@", tag, outputURL.path);
}

static BOOL MADUxB1TextsContain(NSArray<NSString *> *texts, NSArray<NSString *> *expected) {
	for (NSString *value in expected) {
		if (![texts containsObject:value]) return NO;
	}
	return YES;
}

- (void)testStage3E3B1SmallAggregatePlacementsVisiblePages {
	setenv("MAD_3E3B1_CAPTURE_SECTIONS", "1", 1);
	NSString *sample = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_SMALL_SAMPLE"];
	if (sample.length == 0) {
		XCTSkip(@"Set MAD_3E3B1_SMALL_SAMPLE to a staged synthetic sample name.");
	}
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	NSURL *madURL = [directory URLByAppendingPathComponent:[sample stringByAppendingPathExtension:@"mad"]];
	if (![[NSFileManager defaultManager] fileExistsAtPath:madURL.path]) {
		XCTSkip(@"Stage the small synthetic document in the app-group Documents/MADUX3LiveEmployees directory.");
	}
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"open failed");
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
	UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
									: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
	window.frame = CGRectMake(0, 0, 402, 874);
	window.rootViewController = viewer;
	[viewer loadViewIfNeeded];
	[window makeKeyAndVisible];
	[self runMainLoopFor:0.25];
	if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
		[viewer viewDidAppear:NO];
	}
	NSArray<NSError *> *errors = nil;
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	MADAggregateDiagnosticsReset();
#endif
	double firstRefreshStartMs = MADLiveUptimeMs();
	MADOperationRefreshReload *refresh = [self liveRefreshDocument:document viewer:viewer
															timeout:60.0 errorsOut:&errors];
	double firstRefreshMs = MADLiveUptimeMs() - firstRefreshStartMs;
	XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"refresh failed: %@", errors);
	XCTAssertEqual(errors.count, (NSUInteger)0);
	XCTAssertTrue(document.resultVerified, @"result not verified");
	[self liveWaitForPages:viewer timeout:15.0];
	NSString *firstRefreshDiag = MAD_UXB1_TAKE_DIAG(@"small-first-refresh") ?: @"";
	NSUInteger rows = document.currentResult.numberOfRows;
	NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
	XCTAssertEqual(rows, (NSUInteger)32);
	XCTAssertEqual(pages, (NSUInteger)5);
	NSString *firstGeneration = [document.currentResult.identifier copy];
	MADPrintPageRenderer *renderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
	NSMutableArray<NSDictionary *> *draws = [NSMutableArray array];
	NSDictionary *page0First = [self uxb1DrawPageIndex:0 category:@"page-1" phase:@"small-page0-first"
											 renderer:renderer document:document];
	[draws addObject:page0First];
	NSDictionary *page0Redraw = [self uxb1DrawPageIndex:0 category:@"page-1" phase:@"small-page0-redraw"
											  renderer:renderer document:document];
	[draws addObject:page0Redraw];
	NSDictionary *page1First = [self uxb1DrawPageIndex:1 category:@"page-2" phase:@"small-page1-first"
											  renderer:renderer document:document];
	[draws addObject:page1First];
	NSDictionary *page0Return = [self uxb1DrawPageIndex:0 category:@"page-1" phase:@"small-page0-return"
											  renderer:renderer document:document];
	[draws addObject:page0Return];
	MADPrintPageRenderer *recreated = [[MADPrintPageRenderer alloc] initWithDataSource:document];
	NSDictionary *page0Recreated = [self uxb1DrawPageIndex:0 category:@"page-1" phase:@"small-page0-recreated"
												 renderer:recreated document:document];
	[draws addObject:page0Recreated];
	NSArray<NSError *> *secondErrors = nil;
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	MADAggregateDiagnosticsReset();
#endif
	double secondRefreshStartMs = MADLiveUptimeMs();
	MADOperationRefreshReload *second = [self liveRefreshDocument:document viewer:viewer
														   timeout:60.0 errorsOut:&secondErrors];
	double secondRefreshMs = MADLiveUptimeMs() - secondRefreshStartMs;
	XCTAssertTrue(second.isFinished && second.completedSuccessfully, @"second refresh failed: %@", secondErrors);
	XCTAssertTrue(document.resultVerified, @"second result not verified");
	[self liveWaitForPages:viewer timeout:15.0];
	NSString *secondRefreshDiag = MAD_UXB1_TAKE_DIAG(@"small-second-refresh") ?: @"";
	NSString *secondGeneration = [document.currentResult.identifier copy];
	XCTAssertNotEqualObjects(firstGeneration, secondGeneration, @"refresh must publish a new generation");
	MADPrintPageRenderer *afterRefresh = [[MADPrintPageRenderer alloc] initWithDataSource:document];
	NSDictionary *page0AfterRefresh = [self uxb1DrawPageIndex:0 category:@"page-1" phase:@"small-page0-after-refresh"
													renderer:afterRefresh document:document];
	[draws addObject:page0AfterRefresh];

	NSArray<NSDictionary *> *sections0 = page0First[@"sections"] ?: @[];
	NSArray<NSDictionary *> *sections0Redraw = page0Redraw[@"sections"] ?: @[];
	NSArray<NSDictionary *> *sections1 = page1First[@"sections"] ?: @[];
	NSArray<NSDictionary *> *sections0Return = page0Return[@"sections"] ?: @[];
	NSArray<NSDictionary *> *sections0Recreated = page0Recreated[@"sections"] ?: @[];
	NSArray<NSDictionary *> *sections0AfterRefresh = page0AfterRefresh[@"sections"] ?: @[];
	XCTAssertEqualObjects(page0First[@"bodyIds"], (@[ @"1", @"2", @"3", @"4", @"5", @"6", @"7" ]));
	XCTAssertEqualObjects(page1First[@"bodyIds"], (@[ @"8", @"9", @"10", @"11", @"12", @"13", @"14" ]));
	XCTAssertEqualObjects(page0Redraw[@"bodyIds"], page0First[@"bodyIds"]);
	XCTAssertEqualObjects(page0Return[@"bodyIds"], page0First[@"bodyIds"]);
	XCTAssertEqualObjects(page0Recreated[@"bodyIds"], page0First[@"bodyIds"]);
	XCTAssertEqualObjects(page0AfterRefresh[@"bodyIds"], page0First[@"bodyIds"]);
	XCTAssertNotEqualObjects(page0Redraw[@"pageRepresentationIdentity"], page0First[@"pageRepresentationIdentity"]);
	XCTAssertEqualObjects(sections0Redraw, sections0, @"repeated redraw must render the same values");
	XCTAssertEqualObjects(sections0Return, sections0, @"returned page must render the same values");
	XCTAssertEqualObjects(sections0Recreated, sections0, @"recreated renderer must render the same values");
	XCTAssertEqualObjects(sections0AfterRefresh, sections0, @"refreshed snapshot must render the same values");
	NSArray<NSString *> *reportHeader0 = MADUxB1TextsForSectionKind(sections0, MADDocumentSectionTypeReportHeader, -1);
	XCTAssertTrue(MADUxB1TextsContain(reportHeader0, (@[ @"$1,254.72", @"1.254,7178\u00a0€", @"32", @"39.2099",
		@"-100.0000", @"1000.0001", @"100.0000", @"12.1212" ])), @"report header: %@", reportHeader0);
	NSArray<NSString *> *pageHeader0 = MADUxB1TextsForSectionKind(sections0, MADDocumentSectionTypePageHeader, -1);
	XCTAssertTrue(MADUxB1TextsContain(pageHeader0, (@[ @"1094.7258", @"7", @"156.3894", @"-25.5000", @"1000.0001",
		@"100.0000", @"1254.7178" ])), @"page header: %@", pageHeader0);
	NSArray<NSString *> *groupHeader0 = MADUxB1TextsForSectionKind(sections0, MADDocumentSectionTypeGroupHeader, 0);
	XCTAssertTrue(MADUxB1TextsContain(groupHeader0, (@[ @"Alpha", @"1128.0591", @"8", @"141.0074", @"-25.5000",
		@"1000.0001", @"100.0000", @"33.3333", @"1254.7178" ])), @"group header: %@", groupHeader0);
	NSArray<NSString *> *teamHeaderCore = MADUxB1TextsForSectionKind(sections0, MADDocumentSectionTypeGroupHeader, 1);
	XCTAssertTrue(MADUxB1TextsContain(teamHeaderCore, (@[ @"Core", @"86.8456", @"4", @"1254.7178" ])), @"team header: %@", teamHeaderCore);
	NSArray<NSString *> *teamFooterCore = MADUxB1TextsForSectionKind(sections0, MADDocumentSectionTypeGroupFooter, 1);
	XCTAssertTrue(MADUxB1TextsContain(teamFooterCore, (@[ @"86.8456", @"100.0000", @"12.3456", @"4" ])), @"team footer: %@", teamFooterCore);
	NSArray<NSString *> *pageFooter0 = MADUxB1TextsForSectionKind(sections0, MADDocumentSectionTypePageFooter, -1);
	XCTAssertTrue(MADUxB1TextsContain(pageFooter0, (@[ @"1094.7258", @"7", @"156.3894", @"1254.7178" ])), @"page footer: %@", pageFooter0);
	XCTAssertEqual(MADUxB1TextsForSectionKind(sections0, MADDocumentSectionTypeReportFooter, -1).count, (NSUInteger)0);
	for (NSDictionary *section in sections0) {
		if ([section[@"type"] integerValue] != (NSInteger)MADDocumentSectionTypeBody) continue;
		NSArray<NSString *> *bodyTexts = [section[@"lines"] valueForKey:@"text"];
		XCTAssertTrue(MADUxB1TextsContain(bodyTexts, (@[ @"1254.7178", @"1094.7258", @"8", @"39.2099", @"12.1212" ])),
					  @"detail row: %@", bodyTexts);
	}
	NSArray<NSString *> *pageHeader1 = MADUxB1TextsForSectionKind(sections1, MADDocumentSectionTypePageHeader, -1);
	XCTAssertTrue(MADUxB1TextsContain(pageHeader1, (@[ @"12.4167", @"7", @"1.7738", @"-100.0000", @"50.5000",
		@"33.3333", @"2.2222", @"1254.7178" ])), @"page 2 header: %@", pageHeader1);
	NSArray<NSString *> *alphaFooter = MADUxB1TextsForSectionKind(sections1, MADDocumentSectionTypeGroupFooter, 0);
	XCTAssertTrue(MADUxB1TextsContain(alphaFooter, (@[ @"1128.0591", @"8", @"141.0074", @"-25.5000", @"1000.0001",
		@"100.0000", @"33.3333" ])), @"alpha footer: %@", alphaFooter);
	NSArray<NSString *> *betaHeader = MADUxB1TextsForSectionKind(sections1, MADDocumentSectionTypeGroupHeader, 0);
	XCTAssertTrue(MADUxB1TextsContain(betaHeader, (@[ @"Beta", @"-13.1389", @"-1.6424", @"0.0001", @"4.4444" ])),
				  @"beta header: %@", betaHeader);
	NSArray<NSString *> *betaCoreFooter = MADUxB1TextsForSectionKind(sections1, MADDocumentSectionTypeGroupFooter, 1);
	XCTAssertTrue(MADUxB1TextsContain(betaCoreFooter, (@[ @"-24.2499", @"0.0001", @"25.2500", @"4" ])),
				  @"beta core footer: %@", betaCoreFooter);
	NSArray<NSString *> *betaFieldHeader = MADUxB1TextsForSectionKind(sections1, MADDocumentSectionTypeGroupHeader, 1);
	XCTAssertTrue(MADUxB1TextsContain(betaFieldHeader, (@[ @"Field", @"11.1110", @"4" ])),
				  @"beta field header: %@", betaFieldHeader);
	NSArray<NSString *> *pageFooter1 = MADUxB1TextsForSectionKind(sections1, MADDocumentSectionTypePageFooter, -1);
	XCTAssertTrue(MADUxB1TextsContain(pageFooter1, (@[ @"12.4167", @"7", @"1.7738", @"1254.7178" ])), @"page 2 footer: %@", pageFooter1);
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"rows": @(rows),
		@"pages": @(pages),
		@"firstGeneration": firstGeneration ?: @"",
		@"secondGeneration": secondGeneration ?: @"",
		@"firstRefreshMs": @(firstRefreshMs),
		@"secondRefreshMs": @(secondRefreshMs),
		@"firstRefreshDiag": firstRefreshDiag ?: @"",
		@"secondRefreshDiag": secondRefreshDiag ?: @"",
		@"draws": draws,
		@"memoryMB": @(MADLivePhysFootprintMB()),
	};
	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_SMALL_TAG"] ?: @"run";
	NSURL *outputURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3b1-small-%@.plist", tag]];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3B1 SMALL %@ rows=%lu pages=%lu output=%@", tag,
		  (unsigned long)rows, (unsigned long)pages, outputURL.path);
	window.hidden = YES;
	[self liveCloseDocument:document];
}

/// Stage 3E.3B.1: the existing UX.3 rapid, reverse and near-end scrub checks
/// against an aggregate-free and an aggregate-bearing control layout.  Skipped
/// unless MAD_3E3B1_SCRUB_SAMPLES names staged synthetic samples.
- (void)testStage3E3B1ScrubChecksOnAggregatePages {
	NSString *samplesParam = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_SCRUB_SAMPLES"] ?: @"agg_none,agg_both";
	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_SCRUB_TAG"] ?: @"run";
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	NSMutableDictionary *sampleResults = [NSMutableDictionary dictionary];
	for (NSString *sample in [samplesParam componentsSeparatedByString:@","]) {
		NSString *name = [sample stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
		if (name.length == 0) continue;
		NSURL *madURL = [directory URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"mad"]];
		if (![[NSFileManager defaultManager] fileExistsAtPath:madURL.path]) {
			XCTSkip(@"Stage the synthetic scrub document in the app-group Documents/MADUX3LiveEmployees directory.");
		}
		MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
		XCTAssertTrue([self liveOpenDocument:document], @"open %@ failed", name);
		MADViewerController *viewer = [MADViewerController newViewerController:document];
		UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
		UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
										: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
		window.frame = CGRectMake(0, 0, 402, 874);
		window.rootViewController = viewer;
		[viewer loadViewIfNeeded];
		[window makeKeyAndVisible];
		[self runMainLoopFor:0.25];
		if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
			[viewer viewDidAppear:NO];
		}
		NSArray<NSError *> *errors = nil;
		double scrubRefreshStartMs = MADLiveUptimeMs();
		MADOperationRefreshReload *refresh = [self liveRefreshDocument:document viewer:viewer
																timeout:240.0 errorsOut:&errors];
		double scrubRefreshMs = MADLiveUptimeMs() - scrubRefreshStartMs;
		XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"%@ refresh failed: %@", name, errors);
		XCTAssertEqual(errors.count, (NSUInteger)0);
		XCTAssertTrue(document.resultVerified, @"%@ result not verified", name);
		[self liveWaitForPages:viewer timeout:180.0];
		NSUInteger rows = document.currentResult.numberOfRows;
		NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertEqual(rows, (NSUInteger)331603, @"%@ rows", name);
		XCTAssertEqual(pages, (NSUInteger)7541, @"%@ pages", name);
		XCTAssertFalse(viewer.labelStatus.isDisplayingErrorStatus,
					   @"%@ viewer error: %@", name, viewer.labelStatus.attributedText.string);

		Method originalMove = class_getInstanceMethod([MADViewerController class], @selector(moveToPageAtIndex:));
		Method replacementMove = class_getInstanceMethod([MADViewerController class], @selector(madbench_moveToPageAtIndex:));
		Method originalDraw = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
		Method replacementDraw = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
		BOOL moveSwizzled = NO, drawSwizzled = NO;
		if (originalMove != NULL && replacementMove != NULL) {
			method_exchangeImplementations(originalMove, replacementMove);
			moveSwizzled = YES;
		}
		if (originalDraw != NULL && replacementDraw != NULL) {
			method_exchangeImplementations(originalDraw, replacementDraw);
			drawSwizzled = YES;
		}
		NSMutableDictionary<NSString *, id> *scenarios = [NSMutableDictionary dictionary];
		@try {
			__block uint64_t randomState = 0;
			NSUInteger (^randomIndex)(NSUInteger, NSUInteger) = ^NSUInteger(NSUInteger lower, NSUInteger span) {
				randomState = randomState * 6364136223846793005ULL + 1442695040888963407ULL;
				uint64_t r = randomState >> 33;
				return span > 0 ? lower + (NSUInteger)(r % (uint64_t)span) : lower;
			};
			randomState = 0x12345ULL;
			scenarios[@"rapidScrub"] = [self liveRunInteractiveScenarioNamed:@"rapidScrub"
				viewer:viewer pages:pages frameCount:180 eventsPerFrame:1
				indexProvider:^NSUInteger(NSUInteger __unused frameIndex) {
					return randomIndex(0, pages);
				}] ?: @{};
			randomState = 0xABCDEFULL;
			scenarios[@"nearEndScrub"] = [self liveRunInteractiveScenarioNamed:@"nearEndScrub"
				viewer:viewer pages:pages frameCount:120 eventsPerFrame:1
				indexProvider:^NSUInteger(NSUInteger frameIndex) {
					NSUInteger lower = pages > 500 ? pages - 500 : 0;
					if (frameIndex + 1 == 120) return pages - 1;
					return randomIndex(lower, pages - lower);
				}] ?: @{};
			// A second identical near-end pass observes revisits to the same
			// aggregate-bearing group-ending and final pages within one render.
			randomState = 0xABCDEFULL;
			scenarios[@"nearEndScrubRepeat"] = [self liveRunInteractiveScenarioNamed:@"nearEndScrubRepeat"
				viewer:viewer pages:pages frameCount:120 eventsPerFrame:1
				indexProvider:^NSUInteger(NSUInteger frameIndex) {
					NSUInteger lower = pages > 500 ? pages - 500 : 0;
					if (frameIndex + 1 == 120) return pages - 1;
					return randomIndex(lower, pages - lower);
				}] ?: @{};
			randomState = 0;
			scenarios[@"reverseScrub"] = [self liveRunInteractiveScenarioNamed:@"reverseScrub"
				viewer:viewer pages:pages frameCount:120 eventsPerFrame:1
				indexProvider:^NSUInteger(NSUInteger frameIndex) {
					NSUInteger start = MIN((NSUInteger)5000, pages - 1);
					NSUInteger step = MIN((NSUInteger)20, start);
					NSUInteger offset = frameIndex * step;
					return offset >= start ? 0 : start - offset;
				}] ?: @{};
			id preZoomVisible = [viewer visiblePageViewController];
			UIScrollView *preZoomScroller = [preZoomVisible isKindOfClass:[MADDocumentPageController class]]
				? [(MADDocumentPageController *)preZoomVisible documentScroller] : nil;
			[self runMainLoopFor:0.1];
			if (preZoomScroller == nil && [preZoomVisible isKindOfClass:[MADDocumentPageController class]]) {
				preZoomScroller = [(MADDocumentPageController *)preZoomVisible documentScroller];
			}
			[preZoomScroller setZoomScale:2.0 animated:NO];
			[self runMainLoopFor:0.1];
			double initialZoomScale = preZoomScroller.zoomScale;
			NSMutableDictionary *zoomScenario = [[self liveRunInteractiveScenarioNamed:@"scrubAfterZoom"
				viewer:viewer pages:pages frameCount:60 eventsPerFrame:1
				indexProvider:^NSUInteger(NSUInteger frameIndex) {
					NSUInteger start = MIN((NSUInteger)3000, pages - 1);
					return MIN(start + frameIndex * 50, pages - 1);
				}] mutableCopy] ?: [NSMutableDictionary dictionary];
			id postZoomVisible = [viewer visiblePageViewController];
			UIScrollView *postZoomScroller = [postZoomVisible isKindOfClass:[MADDocumentPageController class]]
				? [(MADDocumentPageController *)postZoomVisible documentScroller] : nil;
			double finalZoomScale = postZoomScroller.zoomScale;
			zoomScenario[@"initialZoomScale"] = @(initialZoomScale);
			zoomScenario[@"finalZoomScale"] = @(finalZoomScale);
			zoomScenario[@"zoomPreserved"] = @(initialZoomScale >= 1.99 && fabs(finalZoomScale - 2.0) < 0.05);
			scenarios[@"scrubAfterZoom"] = zoomScenario;
			for (NSString *scenarioName in @[@"rapidScrub", @"nearEndScrub", @"nearEndScrubRepeat",
											 @"reverseScrub", @"scrubAfterZoom"]) {
				NSDictionary *scenario = scenarios[scenarioName];
				XCTAssertGreaterThan(scenario.count, 0u, @"%@ %@ missing scenario", name, scenarioName);
				[self runMainLoopFor:0.15];
				NSMutableDictionary *drained = [scenario mutableCopy];
				drained[@"memoryDrainedMB"] = @(MADLivePhysFootprintMB());
				scenarios[scenarioName] = [drained copy];
				XCTAssertEqualObjects(scenario[@"finalPageCorrect"], @YES,
									  @"%@ %@ final visible page: %@", name, scenarioName, scenario);
				XCTAssertEqualObjects(scenario[@"finalStatusSliderAgree"], @YES,
									  @"%@ %@ status/slider disagree", name, scenarioName);
				XCTAssertEqualObjects(scenario[@"finalRenderedPageMatchesVisible"], @YES,
									  @"%@ %@ rendered/visible mismatch", name, scenarioName);
				XCTAssertEqualObjects(scenario[@"finalStableAfterDrain"], @YES,
									  @"%@ %@ not stable after drain", name, scenarioName);
				XCTAssertGreaterThanOrEqual([scenario[@"settlementLatencyMs"] doubleValue], 0.0,
											@"%@ %@ missing settlement", name, scenarioName);
			}
			XCTAssertEqualObjects(scenarios[@"scrubAfterZoom"][@"zoomPreserved"], @YES,
								  @"%@ zoom not preserved: %@", name, scenarios[@"scrubAfterZoom"]);
		} @finally {
			if (drawSwizzled) method_exchangeImplementations(replacementDraw, originalDraw);
			if (moveSwizzled) method_exchangeImplementations(replacementMove, originalMove);
			MADBenchClearVisibilityRecorders();
		}
		sampleResults[name] = @{
			@"rows": @(rows),
			@"pages": @(pages),
			@"refreshMs": @(scrubRefreshMs),
			@"scenarios": scenarios,
			@"memoryStartMB": @(MADLivePhysFootprintMB()),
		};
		window.hidden = YES;
		[self liveCloseDocument:document];
	}
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"tag": tag,
		@"samples": sampleResults,
		@"sourceActivity": @"synthetic refresh published verified cache; scrub scenarios navigate and draw the visible page",
		@"memoryMB": @(MADLivePhysFootprintMB()),
	};
	NSURL *outputURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3b1-scrub-%@.plist", tag]];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3B1 SCRUB %@ output=%@", tag, outputURL.path);
}

/// Stage 3E.3B.1 review: cold full-table total on page one and on the last
/// page, measured as a synchronous main-thread page build (stall) with repeat
/// reuse, plus in-flight refresh cancellation and preserved generation/values.
/// Skipped unless MAD_3E3B1_COLD_SAMPLES names staged synthetic samples.
- (void)testStage3E3B1ColdTotalResponsiveness {
	NSString *samplesParam = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_COLD_SAMPLES"];
	if (samplesParam.length == 0) {
		XCTSkip(@"Set MAD_3E3B1_COLD_SAMPLES to staged synthetic sample names.");
	}
	setenv("MAD_3E3B1_CAPTURE_SECTIONS", "1", 1);
	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B1_COLD_TAG"] ?: @"run";
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	NSMutableDictionary *sampleResults = [NSMutableDictionary dictionary];
	for (NSString *sample in [samplesParam componentsSeparatedByString:@","]) {
		NSString *name = [sample stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
		if (name.length == 0) continue;
		NSURL *madURL = [directory URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"mad"]];
		if (![[NSFileManager defaultManager] fileExistsAtPath:madURL.path]) {
			XCTSkip(@"Stage the synthetic cold-total document in the app-group Documents/MADUX3LiveEmployees directory.");
		}
		MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
		XCTAssertTrue([self liveOpenDocument:document], @"open %@ failed", name);
		// Keep the viewer off-screen through the refresh so page one is not
		// drawn (and its total not evaluated) before the cold measurement.
		MADViewerController *viewer = [MADViewerController newViewerController:document];
		[viewer loadViewIfNeeded];
		NSArray<NSError *> *errors = nil;
		double refreshStart = MADLiveUptimeMs();
		MADOperationRefreshReload *refresh = [self liveRefreshDocument:document viewer:viewer
																	timeout:240.0 errorsOut:&errors];
		double refreshMs = MADLiveUptimeMs() - refreshStart;
		XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"%@ refresh failed: %@", name, errors);
		XCTAssertEqual(errors.count, (NSUInteger)0);
		XCTAssertTrue(document.resultVerified, @"%@ result not verified", name);
		[self liveWaitForPages:viewer timeout:180.0];
		NSUInteger rows = document.currentResult.numberOfRows;
		NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertEqual(rows, (NSUInteger)331603, @"%@ rows", name);
		XCTAssertEqual(pages, (NSUInteger)7541, @"%@ pages", name);
		NSString *generation = [document.currentResult.identifier copy];
		BOOL headerSample = [name containsString:@"header"];
		NSUInteger targetPage = headerSample ? 0 : pages - 1;
		MADPrintPageRenderer *renderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
		double coldStart = MADLiveUptimeMs();
		NSDictionary *cold = [self uxb1DrawPageIndex:targetPage
											category:headerSample ? @"page-1" : @"final"
											   phase:[name stringByAppendingString:@"-cold-first"]
											renderer:renderer document:document];
		double coldWallMs = MADLiveUptimeMs() - coldStart;
		NSDictionary *warm = [self uxb1DrawPageIndex:targetPage
											category:headerSample ? @"page-1" : @"final"
											   phase:[name stringByAppendingString:@"-cold-repeat"]
											renderer:renderer document:document];
		XCTAssertEqualObjects(cold[@"drew"], @YES);
		XCTAssertEqualObjects(warm[@"drew"], @YES);
		XCTAssertEqualObjects(cold[@"renderError"], @"");
		XCTAssertEqualObjects(cold[@"sections"], warm[@"sections"]);
		XCTAssertEqualObjects(cold[@"bodyIds"], warm[@"bodyIds"]);
		NSMutableArray<NSString *> *allTexts = [NSMutableArray array];
		for (NSDictionary *section in cold[@"sections"] ?: @[]) {
			for (NSDictionary *line in section[@"lines"] ?: @[]) {
				if ([line[@"text"] isKindOfClass:[NSString class]]) [allTexts addObject:line[@"text"]];
			}
		}
		if (!headerSample) {
			for (NSDictionary *line in cold[@"footerLines"][@"ReportFooter"] ?: @[]) {
				if ([line[@"text"] isKindOfClass:[NSString class]]) [allTexts addObject:line[@"text"]];
			}
		}
		XCTAssertTrue([allTexts containsObject:@"83728901.1800"], @"%@ missing report total: %@", name, allTexts);

		// Cancel an in-flight refresh and confirm the published result stays.
		MADOperationRefreshReload *cancelled = [[MADOperationRefreshReload alloc]
			initWithDocument:document viewController:(id)viewer
	  databaseConnection:document.database.databaseConnection];
		MADOperationQueue *queue = [[MADOperationQueue alloc] init];
		queue.maxConcurrentOperationCount = 1;
		[queue addOperation:cancelled];
		[self runMainLoopFor:0.05];
		double cancelStart = MADLiveUptimeMs();
		[cancelled cancel];
		[self waitForOperation:cancelled timeout:60.0];
		double cancelMs = MADLiveUptimeMs() - cancelStart;
		XCTAssertFalse(cancelled.completedSuccessfully, @"%@ cancelled refresh must not report success", name);
		XCTAssertTrue(document.resultVerified, @"%@ cancelled refresh damaged previous result", name);
		XCTAssertEqualObjects(document.currentResult.identifier, generation,
							  @"%@ cancelled refresh replaced the published generation", name);
		NSUInteger pagesAfterCancel = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertEqual(pagesAfterCancel, pages, @"%@ cancelled refresh changed page count", name);

		sampleResults[name] = @{
			@"rows": @(rows), @"pages": @(pages), @"refreshMs": @(refreshMs),
			@"targetPage": @(targetPage),
			@"coldLatencyMs": cold[@"latencyMs"] ?: @0,
			@"coldWallMs": @(coldWallMs),
			@"warmLatencyMs": warm[@"latencyMs"] ?: @0,
			@"coldDiagnostics": cold[@"diagnostics"] ?: @"",
			@"warmDiagnostics": warm[@"diagnostics"] ?: @"",
			@"cancelLatencyMs": @(cancelMs),
			@"sampleStatus": @{ @"ok": @YES },
		};
		[self liveCloseDocument:document];
	}
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"tag": tag,
		@"samples": sampleResults,
		@"memoryMB": @(MADLivePhysFootprintMB()),
	};
	NSURL *outputURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3b1-cold-%@.plist", tag]];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3B1 COLD %@ output=%@", tag, outputURL.path);
}

#pragma mark - Stage 3E.3B.2 navigation cost and lifecycle memory

- (nullable NSDictionary *)liveRunFirstPageThumbnailScenarioForViewer:(MADViewerController *)viewer
																 pages:(NSUInteger)pages {
	if (viewer == nil || pages == 0) return nil;
	id track = [viewer.pageSlider valueForKey:@"slider"];
	if (track == nil) return nil;
	// Start away from page one so the measured slider event installs a new page-one
	// controller and draws it (the thumbnail is scheduled from that draw).
	NSUInteger destination = pages > 1 ? 1 : 0;
	if (destination != 0) {
		[viewer moveToPageAtIndex:destination];
		[self runMainLoopFor:0.25];
	}
	MADBenchResetVisibilityRecorders();
	MAD3E3B2ResetThumbnailRecorders();
	gMAD3E3B2ThumbnailRecording = YES;
	double cpuStart = MADLiveProcessCPUSeconds();
	double threadStart = MADLiveThreadCPUSeconds();
	double memoryBefore = MADLivePhysFootprintMB();
	double wallStart = MADLiveUptimeMs();
	double inputMs = MADLiveUptimeMs();
	float pageZeroSliderValue = [MADPageSlider sliderValueForPageIndex:0 numberOfPages:pages];
	[track setValue:@(pageZeroSliderValue) forKey:@"value"];
	[track sendActionsForControlEvents:UIControlEventValueChanged];
	double finalInputMs = MADLiveUptimeMs();
	[track sendActionsForControlEvents:UIControlEventTouchUpInside];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
	while (deadline.timeIntervalSinceNow > 0 &&
		   (gMADBenchDrawnPageNumbers.count == 0 || gMAD3E3B2ThumbnailCalls == 0)) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
	}
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	[result addEntriesFromDictionary:[self liveFinalStateDictionaryForViewer:viewer
																 finalIndex:0
																	  pages:pages
															   finalInputMs:finalInputMs]];
	// Let the queued square render, PNG encode and main-queue completion drain.
	[self runMainLoopFor:0.5];
	double cpuEnd = MADLiveProcessCPUSeconds();
	double threadEnd = MADLiveThreadCPUSeconds();
	double wallEnd = MADLiveUptimeMs();
	double memoryAfter = MADLivePhysFootprintMB();
	double firstDrawTime = gMADBenchDrawnTimesMs.firstObject ? gMADBenchDrawnTimesMs.firstObject.doubleValue : finalInputMs;
	gMAD3E3B2ThumbnailRecording = NO;
	NSSet<NSNumber *> *deliveredPages = [NSSet setWithArray:gMADBenchDeliveredNavigationPages];
	NSSet<NSString *> *controllerIdentities = [NSSet setWithArray:gMADBenchVisibleControllerIdentities];
	[result addEntriesFromDictionary:@{
		@"name": @"firstPageThumbnail",
		@"pages": @(pages),
		@"inputToDeliveryMs": @(MAX(0.0, (gMADBenchMoveTimesMs.lastObject ?: @0).doubleValue - inputMs)),
		@"inputToFirstDrawMs": @(MAX(0.0, firstDrawTime - inputMs)),
		@"navigationRequests": @(gMADBenchMovePages.count),
		@"distinctDeliveredPages": @(deliveredPages.count),
		@"distinctInstalledPageControllers": @(controllerIdentities.count),
		@"drawEvents": @(gMADBenchDrawnPageNumbers.count),
		@"renderedPageNumbers": [gMADBenchDrawnPageNumbers copy] ?: @[],
		@"obsoleteDrawEvents": @(gMADBenchObsoleteDrawEvents),
		@"thumbnailCalls": @(gMAD3E3B2ThumbnailCalls),
		@"thumbnailNonNilCalls": @(gMAD3E3B2ThumbnailNonNilCalls),
		@"thumbnailMainThreadMs": @(gMAD3E3B2ThumbnailDurationMs),
		@"memoryBeforeMB": @(memoryBefore),
		@"memoryAfterMB": @(memoryAfter),
		@"activeWallMs": @(wallEnd - wallStart),
		@"processCPUSeconds": @(cpuEnd >= 0.0 && cpuStart >= 0.0 ? cpuEnd - cpuStart : -1.0),
		@"mainThreadCPUSeconds": @(threadEnd >= 0.0 && threadStart >= 0.0 ? threadEnd - threadStart : -1.0),
	}];
	MADBenchClearVisibilityRecorders();
	return [result copy];
}

- (void)testStage3E3B2ViewerNavigationCostAndThumbnail {
	NSString *sample = NSProcessInfo.processInfo.environment[@"MAD_3E3B2_NAV_SAMPLE"];
	if (sample.length == 0) {
		XCTSkip(@"Set MAD_3E3B2_NAV_SAMPLE to a staged synthetic sample name.");
	}
	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B2_NAV_TAG"] ?: @"run";
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	NSURL *madURL = [directory URLByAppendingPathComponent:[sample stringByAppendingFormat:@".mad"]];
	NSString *navigationPath = madURL.path ?: @"";
	if (navigationPath.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:navigationPath]) {
		XCTSkip(@"Stage the synthetic navigation sample in the app-group Documents/MADUX3LiveEmployees directory.");
	}
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"open %@ failed", sample);
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
	UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
									: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
	window.frame = CGRectMake(0, 0, 402, 874);
	window.rootViewController = viewer;
	[viewer loadViewIfNeeded];
	[window makeKeyAndVisible];
	[self runMainLoopFor:0.25];
	if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
		[viewer viewDidAppear:NO];
	}
	NSArray<NSError *> *errors = nil;
	double refreshStart = MADLiveUptimeMs();
	MADOperationRefreshReload *refresh = [self liveRefreshDocument:document viewer:viewer
															timeout:240.0 errorsOut:&errors];
	double refreshMs = MADLiveUptimeMs() - refreshStart;
	XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"%@ refresh failed: %@", sample, errors);
	XCTAssertEqual(errors.count, (NSUInteger)0);
	XCTAssertTrue(document.resultVerified, @"%@ result not verified", sample);
	[self liveWaitForPages:viewer timeout:180.0];
	NSUInteger rows = document.currentResult.numberOfRows;
	NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
	XCTAssertGreaterThan(pages, (NSUInteger)100, @"%@ pages", sample);
	MADLabelStatus *navigationStatus = viewer.labelStatus;
	XCTAssertFalse(navigationStatus.isDisplayingErrorStatus, @"%@ viewer error: %@", sample,
				   navigationStatus.attributedText.string);
	NSDictionary *afterRefreshSnapshot = MADLiveMemorySnapshot();

	Method originalMove = class_getInstanceMethod([MADViewerController class], @selector(moveToPageAtIndex:));
	Method replacementMove = class_getInstanceMethod([MADViewerController class], @selector(madbench_moveToPageAtIndex:));
	Method originalDraw = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
	Method replacementDraw = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
	Method originalThumb = class_getClassMethod([MADImageThumbnail class], @selector(newImageThumbnailWithRenderer:));
	Method replacementThumb = class_getClassMethod([MADImageThumbnail class], @selector(mad3e3b2_newImageThumbnailWithRenderer:));
	BOOL moveSwizzled = NO, drawSwizzled = NO, thumbSwizzled = NO;
	if (originalMove != NULL && replacementMove != NULL) {
		method_exchangeImplementations(originalMove, replacementMove);
		moveSwizzled = YES;
	}
	if (originalDraw != NULL && replacementDraw != NULL) {
		method_exchangeImplementations(originalDraw, replacementDraw);
		drawSwizzled = YES;
	}
	if (originalThumb != NULL && replacementThumb != NULL) {
		method_exchangeImplementations(originalThumb, replacementThumb);
		thumbSwizzled = YES;
	}
	NSMutableDictionary<NSString *, id> *scenarios = [NSMutableDictionary dictionary];
	@try {
		__block uint64_t randomState = 0x12345ULL;
		NSUInteger (^randomIndex)(NSUInteger, NSUInteger) = ^NSUInteger(NSUInteger lower, NSUInteger span) {
			randomState = randomState * 6364136223846793005ULL + 1442695040888963407ULL;
			uint64_t r = randomState >> 33;
			return span > 0 ? lower + (NSUInteger)(r % (uint64_t)span) : lower;
		};
		scenarios[@"rapidScrub"] = [self liveRunInteractiveScenarioNamed:@"rapidScrub"
			viewer:viewer pages:pages frameCount:180 eventsPerFrame:1
			indexProvider:^NSUInteger(NSUInteger __unused frameIndex) {
				return randomIndex(0, pages);
			}] ?: @{};
		randomState = 0xABCDEFULL;
		scenarios[@"nearEndScrub"] = [self liveRunInteractiveScenarioNamed:@"nearEndScrub"
			viewer:viewer pages:pages frameCount:120 eventsPerFrame:1
			indexProvider:^NSUInteger(NSUInteger frameIndex) {
				NSUInteger lower = pages > 500 ? pages - 500 : 0;
				if (frameIndex + 1 == 120) return pages - 1;
				return randomIndex(lower, pages - lower);
			}] ?: @{};
		randomState = 0xABCDEFULL;
		scenarios[@"nearEndScrubRepeat"] = [self liveRunInteractiveScenarioNamed:@"nearEndScrubRepeat"
			viewer:viewer pages:pages frameCount:120 eventsPerFrame:1
			indexProvider:^NSUInteger(NSUInteger frameIndex) {
				NSUInteger lower = pages > 500 ? pages - 500 : 0;
				if (frameIndex + 1 == 120) return pages - 1;
				return randomIndex(lower, pages - lower);
			}] ?: @{};
		randomState = 0;
		scenarios[@"reverseScrub"] = [self liveRunInteractiveScenarioNamed:@"reverseScrub"
			viewer:viewer pages:pages frameCount:120 eventsPerFrame:1
			indexProvider:^NSUInteger(NSUInteger frameIndex) {
				NSUInteger start = MIN((NSUInteger)5000, pages - 1);
				NSUInteger step = MIN((NSUInteger)20, start);
				NSUInteger offset = frameIndex * step;
				return offset >= start ? 0 : start - offset;
			}] ?: @{};
		id preZoomVisible = [viewer visiblePageViewController];
		UIScrollView *preZoomScroller = [preZoomVisible isKindOfClass:[MADDocumentPageController class]]
			? [(MADDocumentPageController *)preZoomVisible documentScroller] : nil;
		[self runMainLoopFor:0.1];
		if (preZoomScroller == nil && [preZoomVisible isKindOfClass:[MADDocumentPageController class]]) {
			preZoomScroller = [(MADDocumentPageController *)preZoomVisible documentScroller];
		}
		[preZoomScroller setZoomScale:2.0 animated:NO];
		[self runMainLoopFor:0.1];
		double initialZoomScale = preZoomScroller.zoomScale;
		NSMutableDictionary *zoomScenario = [[self liveRunInteractiveScenarioNamed:@"scrubAfterZoom"
			viewer:viewer pages:pages frameCount:60 eventsPerFrame:1
			indexProvider:^NSUInteger(NSUInteger frameIndex) {
				NSUInteger start = MIN((NSUInteger)3000, pages - 1);
				return MIN(start + frameIndex * 50, pages - 1);
			}] mutableCopy] ?: [NSMutableDictionary dictionary];
		id postZoomVisible = [viewer visiblePageViewController];
		UIScrollView *postZoomScroller = [postZoomVisible isKindOfClass:[MADDocumentPageController class]]
			? [(MADDocumentPageController *)postZoomVisible documentScroller] : nil;
		double finalZoomScale = postZoomScroller.zoomScale;
		zoomScenario[@"initialZoomScale"] = @(initialZoomScale);
		zoomScenario[@"finalZoomScale"] = @(finalZoomScale);
		zoomScenario[@"zoomPreserved"] = @(initialZoomScale >= 1.99 && fabs(finalZoomScale - 2.0) < 0.05);
		scenarios[@"scrubAfterZoom"] = zoomScenario;
		NSUInteger directIndex = pages > 1234 ? 1233 : 0;
		NSString *directText = pages > 1234 ? @"1,234" : @"1";
		NSMutableDictionary *direct = [[self liveRunDirectPageEntryForViewer:viewer pages:pages
			text:directText expectedIndex:directIndex] mutableCopy] ?: [NSMutableDictionary dictionary];
		scenarios[@"directPageEntry"] = [direct copy];
		scenarios[@"firstPageThumbnail"] = [self liveRunFirstPageThumbnailScenarioForViewer:viewer pages:pages] ?: @{};
		[self runMainLoopFor:0.2];
		for (NSString *name in @[@"rapidScrub", @"nearEndScrub", @"nearEndScrubRepeat",
								 @"reverseScrub", @"scrubAfterZoom", @"directPageEntry", @"firstPageThumbnail"]) {
			NSDictionary *scenario = scenarios[name];
			XCTAssertGreaterThan(scenario.count, 0u, @"%@ %@ missing scenario", sample, name);
			XCTAssertEqualObjects(scenario[@"finalPageCorrect"], @YES,
								  @"%@ %@ final visible page: %@", sample, name, scenario);
			XCTAssertEqualObjects(scenario[@"finalStatusSliderAgree"], @YES, @"%@ %@ status/slider disagree", sample, name);
			XCTAssertEqualObjects(scenario[@"finalRenderedPageMatchesVisible"], @YES, @"%@ %@ final render mismatch", sample, name);
			XCTAssertEqualObjects(scenario[@"finalStableAfterDrain"], @YES, @"%@ %@ not stable after drain", sample, name);
			XCTAssertGreaterThanOrEqual([scenario[@"settlementLatencyMs"] doubleValue], 0.0,
										@"%@ %@ missing settlement", sample, name);
		}
		XCTAssertEqualObjects(scenarios[@"scrubAfterZoom"][@"zoomPreserved"], @YES,
							  @"%@ zoom not preserved: %@", sample, scenarios[@"scrubAfterZoom"]);
		XCTAssertGreaterThan([scenarios[@"rapidScrub"][@"processCPUSeconds"] doubleValue], 0.0,
							 @"%@ rapid scrub CPU missing", sample);
		XCTAssertGreaterThan([scenarios[@"rapidScrub"][@"frameInterval"][@"count"] unsignedIntegerValue], 0u,
							 @"%@ rapid scrub cadence missing", sample);
		if (thumbSwizzled) {
			XCTAssertGreaterThan([scenarios[@"firstPageThumbnail"][@"thumbnailCalls"] unsignedIntegerValue], 0u,
								 @"%@ first-page draw did not request thumbnail work", sample);
			XCTAssertGreaterThan([scenarios[@"firstPageThumbnail"][@"thumbnailNonNilCalls"] unsignedIntegerValue], 0u,
								 @"%@ first-page thumbnail was nil", sample);
		}
	} @finally {
		gMAD3E3B2ThumbnailRecording = NO;
		if (thumbSwizzled) method_exchangeImplementations(replacementThumb, originalThumb);
		if (drawSwizzled) method_exchangeImplementations(replacementDraw, originalDraw);
		if (moveSwizzled) method_exchangeImplementations(replacementMove, originalMove);
		MADBenchClearVisibilityRecorders();
	}
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"simulatorDevice": NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"unknown",
		@"tag": tag,
		@"sample": sample,
		@"rows": @(rows),
		@"pages": @(pages),
		@"refreshMs": @(refreshMs),
		@"memoryAfterRefresh": afterRefreshSnapshot,
		@"swizzles": @{ @"move": @(moveSwizzled), @"draw": @(drawSwizzled), @"thumbnail": @(thumbSwizzled) },
		@"scenarios": scenarios,
		@"memoryMB": @(MADLivePhysFootprintMB()),
		@"sourceActivity": @"synthetic refresh published verified cache; navigation and thumbnail measure cache-backed rendering",
	};
	NSURL *outputURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3b2-nav-%@.plist", tag]];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3B2 NAV %@ sample=%@ pages=%lu output=%@", tag, sample, (unsigned long)pages, outputURL.path);
	window.hidden = YES;
	[self liveCloseDocument:document];
}

- (void)liveWriteHandshakeAtDirectory:(NSString *)handshakeDirectory
								  cycle:(NSString *)cycleLabel
								  phase:(NSString *)phase {
	if (handshakeDirectory.length == 0) return;
	static NSUInteger sequence = 0;
	sequence++;
	NSString *token = [NSString stringWithFormat:@"%@-%lu-%d", cycleLabel, (unsigned long)sequence, getpid()];
	NSDictionary *request = @{
		@"token": token,
		@"cycle": cycleLabel,
		@"phase": phase,
		@"pid": @(getpid()),
		@"sequence": @(sequence),
	};
	NSData *json = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
	NSString *requestPath = [handshakeDirectory stringByAppendingPathComponent:@"request.json"];
	[json writeToFile:requestPath atomically:YES];
	NSString *ackPath = [handshakeDirectory stringByAppendingPathComponent:@"ack.txt"];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:90.0];
	while (deadline.timeIntervalSinceNow > 0) {
		NSString *ack = [NSString stringWithContentsOfFile:ackPath encoding:NSUTF8StringEncoding error:NULL];
		if ([ack isEqualToString:token]) break;
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
	}
}

- (NSDictionary *)livePerformMemoryCycleForDocumentURL:(NSURL *)madURL
																		 exportURL:(NSURL *)exportURL
																			 label:(NSString *)cycleLabel {
	NSMutableDictionary *cycle = [NSMutableDictionary dictionary];
	__weak MADocument *weakDocument = nil;
	__weak MADViewerController *weakViewer = nil;
	__weak UIWindow *weakWindow = nil;
	__weak id weakPageController = nil;
	__weak MADOperationRefreshReload *weakRefresh = nil;
	double closeStart = 0.0;
	@autoreleasepool {
		[self runMainLoopFor:0.3];
		cycle[@"idleBeforeOpen"] = MADLiveMemorySnapshot();
		double openStart = MADLiveUptimeMs();
		MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
		weakDocument = document;
		BOOL opened = [self liveOpenDocument:document];
		XCTAssertTrue(opened, @"cycle %@ open failed", cycleLabel);
		cycle[@"openMs"] = @(MADLiveUptimeMs() - openStart);
		cycle[@"afterOpen"] = MADLiveMemorySnapshot();

		MADViewerController *viewer = [MADViewerController newViewerController:document];
		weakViewer = viewer;
		UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
		UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
										: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
		window.frame = CGRectMake(0, 0, 402, 874);
		window.rootViewController = viewer;
		weakWindow = window;
		[viewer loadViewIfNeeded];
		[window makeKeyAndVisible];
		[self runMainLoopFor:0.25];
		if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
			[viewer viewDidAppear:NO];
		}
		double refreshStart = MADLiveUptimeMs();
		NSArray<NSError *> *errors = nil;
		MADOperationRefreshReload *refresh = [self liveRefreshDocument:document viewer:viewer
																						timeout:120.0 errorsOut:&errors];
		weakRefresh = refresh;
		XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"cycle %@ refresh failed: %@", cycleLabel, errors);
		XCTAssertEqual(errors.count, (NSUInteger)0, @"cycle %@ refresh errors", cycleLabel);
		XCTAssertTrue(document.resultVerified, @"cycle %@ result not verified", cycleLabel);
		[self liveWaitForPages:viewer timeout:60.0];
		NSUInteger rows = document.currentResult.numberOfRows;
		NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertGreaterThan(rows, (NSUInteger)0, @"cycle %@ rows", cycleLabel);
		XCTAssertGreaterThan(pages, (NSUInteger)0, @"cycle %@ pages", cycleLabel);
		cycle[@"rows"] = @(rows);
		cycle[@"pages"] = @(pages);
		cycle[@"refreshMs"] = @(MADLiveUptimeMs() - refreshStart);
		cycle[@"afterRefresh"] = MADLiveMemorySnapshot();

		id pageController = [viewer visiblePageViewController];
		weakPageController = pageController;
		NSUInteger scrubTarget = pages > 2 ? pages / 2 : pages - 1;
		NSDictionary *scrub = [self liveRunInteractiveScenarioNamed:@"cycleScrub"
			viewer:viewer pages:pages frameCount:30 eventsPerFrame:1
			indexProvider:^NSUInteger(NSUInteger event) {
				if (event == 0) return pages > 1 ? 1 : 0;
				if (event == 1) return 0;
				if (event + 1 == 30) return scrubTarget;
				NSUInteger next = ((event * 17 + 3) % pages + pages) % pages;
				if (next == scrubTarget) next = (next + 1) % pages;
				return next;
			}];
		XCTAssertNotNil(scrub, @"cycle %@ scrub missing", cycleLabel);
		XCTAssertEqualObjects(scrub[@"finalPageCorrect"], @YES, @"cycle %@ scrub final page", cycleLabel);
		cycle[@"afterScrub"] = MADLiveMemorySnapshot();
		cycle[@"scrub"] = @{
			@"activeWallMs": scrub[@"activeWallMs"] ?: @0,
			@"processCPUSeconds": scrub[@"processCPUSeconds"] ?: @0,
			@"idleProcessCPUSeconds": scrub[@"idleProcessCPUSeconds"] ?: @0,
			@"framesDelivered": scrub[@"framesDelivered"] ?: @0,
			@"drawEvents": scrub[@"drawEvents"] ?: @0,
			@"obsoleteDrawEvents": scrub[@"obsoleteDrawEvents"] ?: @0,
			@"thumbnailCalls": scrub[@"thumbnailCalls"] ?: @0,
			@"thumbnailMainThreadMs": scrub[@"thumbnailMainThreadMs"] ?: @0,
			@"settlementLatencyMs": scrub[@"settlementLatencyMs"] ?: @0,
			@"memoryPeakDuringMB": scrub[@"memoryPeakDuringMB"] ?: @0,
			@"idleFootprintDeltaMB": scrub[@"idleFootprintDeltaMB"] ?: @0,
			@"frameInterval": scrub[@"frameInterval"] ?: @{},
		};

		MADReportExporterJSONReport *exporter = [[MADReportExporterJSONReport alloc] init];
		NSError *exportError = nil;
		double exportStart = MADLiveUptimeMs();
		BOOL exported = [exporter exportDocument:document toURL:exportURL
														options:MADReportExportOptionsDeterministic error:&exportError];
		XCTAssertTrue(exported, @"cycle %@ export failed: %@", cycleLabel, exportError);
		NSNumber *exportSize = nil;
		[exportURL getResourceValue:&exportSize forKey:NSURLFileSizeKey error:NULL];
		cycle[@"exportMs"] = @(MADLiveUptimeMs() - exportStart);
		cycle[@"exportBytes"] = exportSize ?: @0;
		cycle[@"afterExport"] = MADLiveMemorySnapshot();

		window.hidden = YES;
		closeStart = MADLiveUptimeMs();
		[self liveCloseDocument:document];
		refresh = nil;
		exporter = nil;
		pageController = nil;
		[window resignKeyWindow];
		window.rootViewController = nil;
		[viewer willMoveToParentViewController:nil];
		[viewer viewDidDisappear:NO];
		[viewer removeFromParentViewController];
		viewer = nil;
		window = nil;
		document = nil;
	}
	// The autorelease pool holds factory-returned UIKit objects; drain it and
	// any queued run-loop work before judging ownership or taking settled idle.
	NSDate *releaseDeadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
	BOOL anyAlive = YES;
	while (releaseDeadline.timeIntervalSinceNow > 0 && anyAlive) {
		MADocument *strongDocument = weakDocument;
		MADViewerController *strongViewer = weakViewer;
		UIWindow *strongWindow = weakWindow;
		id strongPageController = weakPageController;
		MADOperationRefreshReload *strongRefresh = weakRefresh;
		anyAlive = (strongDocument != nil || strongViewer != nil || strongWindow != nil ||
					strongPageController != nil || strongRefresh != nil);
		if (!anyAlive) break;
		@autoreleasepool {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
	}
	cycle[@"releaseMs"] = @(MADLiveUptimeMs() - closeStart);
	{
		MADocument *remainingDocument = weakDocument;
		MADViewerController *remainingViewer = weakViewer;
		UIWindow *remainingWindow = weakWindow;
		id remainingPageController = weakPageController;
		MADOperationRefreshReload *remainingRefresh = weakRefresh;
		cycle[@"documentReleased"] = @(remainingDocument == nil);
		cycle[@"viewerReleased"] = @(remainingViewer == nil);
		cycle[@"windowReleased"] = @(remainingWindow == nil);
		cycle[@"pageControllerReleased"] = @(remainingPageController == nil);
		cycle[@"refreshOperationReleased"] = @(remainingRefresh == nil);
	}
	[self runMainLoopFor:0.5];
	cycle[@"settledIdle"] = MADLiveMemorySnapshot();
	return [cycle copy];
}

- (void)testStage3E3B2LongLivedMemoryCycles {
	NSString *sample = NSProcessInfo.processInfo.environment[@"MAD_3E3B2_CYCLE_SAMPLE"];
	if (sample.length == 0) {
		XCTSkip(@"Set MAD_3E3B2_CYCLE_SAMPLE to a staged synthetic sample name.");
	}
	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B2_CYCLE_TAG"] ?: @"run";
	NSUInteger measuredCycles = (NSUInteger)MAX((NSInteger)1, [NSProcessInfo.processInfo.environment[@"MAD_3E3B2_CYCLE_COUNT"] integerValue] ?: 10);
	NSUInteger warmupCycles = (NSUInteger)MAX((NSInteger)0, [NSProcessInfo.processInfo.environment[@"MAD_3E3B2_CYCLE_WARMUPS"] integerValue] ?: 1);
	NSString *handshakeDirectory = NSProcessInfo.processInfo.environment[@"MAD_3E3B2_CYCLE_HANDSHAKE_DIR"] ?: @"";
	NSString *graphCyclesParam = NSProcessInfo.processInfo.environment[@"MAD_3E3B2_CYCLE_GRAPH_CYCLES"] ?: @"";
	NSSet<NSString *> *graphCycles = [NSSet setWithArray:
		[graphCyclesParam componentsSeparatedByString:@","]];
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	NSURL *madURL = [directory URLByAppendingPathComponent:[sample stringByAppendingFormat:@".mad"]];
	NSString *madPath = madURL.path ?: @"";
	if (madPath.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:madPath]) {
		XCTSkip(@"Stage the synthetic lifecycle sample in the app-group Documents/MADUX3LiveEmployees directory.");
	}
	Method originalMove = class_getInstanceMethod([MADViewerController class], @selector(moveToPageAtIndex:));
	Method replacementMove = class_getInstanceMethod([MADViewerController class], @selector(madbench_moveToPageAtIndex:));
	Method originalDraw = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
	Method replacementDraw = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
	Method originalThumb = class_getClassMethod([MADImageThumbnail class], @selector(newImageThumbnailWithRenderer:));
	Method replacementThumb = class_getClassMethod([MADImageThumbnail class], @selector(mad3e3b2_newImageThumbnailWithRenderer:));
	BOOL moveSwizzled = NO, drawSwizzled = NO, thumbSwizzled = NO;
	if (originalMove != NULL && replacementMove != NULL) {
		method_exchangeImplementations(originalMove, replacementMove);
		moveSwizzled = YES;
	}
	if (originalDraw != NULL && replacementDraw != NULL) {
		method_exchangeImplementations(originalDraw, replacementDraw);
		drawSwizzled = YES;
	}
	if (originalThumb != NULL && replacementThumb != NULL) {
		method_exchangeImplementations(originalThumb, replacementThumb);
		thumbSwizzled = YES;
	}
	NSMutableArray<NSDictionary *> *cycles = [NSMutableArray array];
	@try {
		gMAD3E3B2ThumbnailRecording = YES;
		NSUInteger totalCycles = warmupCycles + measuredCycles;
		for (NSUInteger cycleIndex = 0; cycleIndex < totalCycles; cycleIndex++) {
			@autoreleasepool {
				BOOL warmup = cycleIndex < warmupCycles;
				NSInteger measuredIndex = warmup ? 0 : (NSInteger)(cycleIndex - warmupCycles + 1);
				NSString *cycleLabel = warmup ? @"0-warmup" : [NSString stringWithFormat:@"%ld", (long)measuredIndex];
				NSURL *exportURL = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
					URLByAppendingPathComponent:[NSString stringWithFormat:@"ux3b2-cycle-%@-%@.json", tag, cycleLabel]];
				NSMutableDictionary *cycle = [[self livePerformMemoryCycleForDocumentURL:madURL
																					 exportURL:exportURL
																						label:cycleLabel] mutableCopy];
				cycle[@"cycle"] = @(measuredIndex);
				cycle[@"warmup"] = @(warmup);
				[cycles addObject:[cycle copy]];
				NSLog(@"UX3B2 CYCLE %@ warmup=%d rows=%lu pages=%lu open=%.1fms refresh=%.1fms export=%.1fms release=%.1fms docReleased=%d viewerReleased=%d windowReleased=%d pageReleased=%d refreshOpReleased=%d footprint=%.2fMB",
					  cycleLabel, warmup ? 1 : 0,
					  [cycle[@"rows"] unsignedIntegerValue], [cycle[@"pages"] unsignedIntegerValue],
					  [cycle[@"openMs"] doubleValue], [cycle[@"refreshMs"] doubleValue],
					  [cycle[@"exportMs"] doubleValue], [cycle[@"releaseMs"] doubleValue],
					  [cycle[@"documentReleased"] boolValue], [cycle[@"viewerReleased"] boolValue],
					  [cycle[@"windowReleased"] boolValue], [cycle[@"pageControllerReleased"] boolValue],
					  [cycle[@"refreshOperationReleased"] boolValue],
					  [cycle[@"settledIdle"][@"physFootprintMB"] doubleValue]);
				if (handshakeDirectory.length > 0 && [graphCycles containsObject:(warmup ? @"0" : cycleLabel)]) {
					[self liveWriteHandshakeAtDirectory:handshakeDirectory cycle:cycleLabel phase:@"settledIdle"];
				}
			}
		}
	} @finally {
		gMAD3E3B2ThumbnailRecording = NO;
		if (thumbSwizzled) method_exchangeImplementations(replacementThumb, originalThumb);
		if (drawSwizzled) method_exchangeImplementations(replacementDraw, originalDraw);
		if (moveSwizzled) method_exchangeImplementations(replacementMove, originalMove);
		MADBenchClearVisibilityRecorders();
	}
	NSDictionary *results = @{
		@"platform": @"iOS Simulator (not physical device)",
		@"simulatorDevice": NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"unknown",
		@"tag": tag,
		@"sample": sample,
		@"warmupCycles": @(warmupCycles),
		@"measuredCycles": @(measuredCycles),
		@"cycles": cycles,
		@"memoryMB": @(MADLivePhysFootprintMB()),
		@"swizzles": @{ @"move": @(moveSwizzled), @"draw": @(drawSwizzled), @"thumbnail": @(thumbSwizzled) },
		@"sourceActivity": @"same long-lived simulator process; each cycle opens, refreshes, scrubs, exports, closes and settles idle",
	};
	NSURL *outputURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3b2-cycles-%@.plist", tag]];
	XCTAssertTrue([results writeToURL:outputURL atomically:YES]);
	NSLog(@"UX3B2 CYCLES %@ warmup=%lu measured=%lu output=%@", tag,
		  (unsigned long)warmupCycles, (unsigned long)measuredCycles, outputURL.path);
}


#pragma mark - Stage 3E.3B.4 visible-page scheduler live acceptance

static NSArray<NSDictionary *> *MAD3E3B4SchedulerPageSections(MADPrintPageRenderer *renderer, NSUInteger pageIndex) {
	if (renderer == nil) return @[];
	MADReportPageRepresentation *representation = [renderer.textRepresentation pageIndex:pageIndex];
	return MADUxB1PageSections(representation);
}

static NSArray<NSString *> *MAD3E3B4SchedulerPageTexts(MADPrintPageRenderer *renderer, NSUInteger pageIndex) {
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (NSDictionary *section in MAD3E3B4SchedulerPageSections(renderer, pageIndex)) {
		for (NSDictionary *line in section[@"lines"]) {
			NSString *text = line[@"text"];
			if ([text isKindOfClass:[NSString class]]) [texts addObject:text];
		}
	}
	return texts;
}

static NSArray<NSString *> *MAD3E3B4SchedulerTextsForSections(NSArray<NSDictionary *> *sections) {
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (NSDictionary *section in sections) {
		for (NSDictionary *line in section[@"lines"]) {
			NSString *text = line[@"text"];
			if ([text isKindOfClass:[NSString class]]) [texts addObject:text];
		}
	}
	return texts;
}

static NSArray<NSString *> *MAD3E3B4AggregateTexts(MADPrintPageRenderer *renderer, NSUInteger pageIndex) {
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (NSDictionary *section in MAD3E3B4SchedulerPageSections(renderer, pageIndex)) {
		for (NSDictionary *line in section[@"lines"]) {
			if ([line[@"kind"] integerValue] == (long long)MADPrintPageElementTypeAggregate) {
				[texts addObject:line[@"text"] ?: @""];
			}
		}
	}
	return texts;
}

static NSData *MAD3E3B4SchedulerPNG(UIView *view) {
	if (view == nil || view.bounds.size.width <= 0 || view.bounds.size.height <= 0) return nil;
	UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
	format.scale = 1.0;
	UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:view.bounds format:format];
	UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
		[view drawViewHierarchyInRect:view.bounds afterScreenUpdates:YES];
	}];
	return UIImagePNGRepresentation(image);
}

static BOOL MAD3E3B4BeginDrawCapture(Method *outOriginal, Method *outReplacement) {
	MADBenchResetVisibilityRecorders();
	Method original = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
	Method replacement = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
	if (original == NULL || replacement == NULL) return NO;
	method_exchangeImplementations(original, replacement);
	if (outOriginal != NULL) *outOriginal = original;
	if (outReplacement != NULL) *outReplacement = replacement;
	return YES;
}

static void MAD3E3B4EndDrawCapture(BOOL installed, Method original, Method replacement) {
	if (installed && original != NULL && replacement != NULL) {
		method_exchangeImplementations(replacement, original);
	}
	MADBenchClearVisibilityRecorders();
}

- (nullable MADViewerController *)liveSchedulerViewerForDocument:(MADocument *)document {
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
	UIWindow *window = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene]
									: [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];
	window.frame = CGRectMake(0, 0, 402, 874);
	window.rootViewController = viewer;
	[viewer loadViewIfNeeded];
	// Retain every host window for the scenario.  A detached page view has no
	// window and is deliberately excluded from visible-page scheduling.
	if (gMAD3E3B4SchedulerHostWindows == nil) gMAD3E3B4SchedulerHostWindows = [NSMutableArray array];
	[gMAD3E3B4SchedulerHostWindows addObject:window];
	[window makeKeyAndVisible];
	[self runMainLoopFor:0.05];
	if ([[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue] == 0) {
		[viewer viewDidAppear:NO];
	}
	return viewer;
}

- (nullable MADOperationRefreshReload *)liveSchedulerRefreshDocument:(MADocument *)document
															 viewer:(MADViewerController *)viewer
															timeout:(NSTimeInterval)timeout
														 errorsOut:(NSArray<NSError *> **)outErrors {
	MADOperationRefreshReload *refresh = [[MADOperationRefreshReload alloc]
		initWithDocument:document
		  viewController:(id)viewer
	  databaseConnection:document.database.databaseConnection];
	[refresh addObserver:viewer];
	[viewer setValue:refresh forKey:@"activeRefreshOperation"];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation:refresh];
	[self waitForOperation:refresh timeout:timeout];
	// Let finishReload's main-queue delivery and the operation's terminal
	// observer delivery run, matching the production refresh completion.  Do not
	// add a long settle wait here so the newly created page's pending aggregate
	// can still be observed by the caller.
	NSDate *deliveryDeadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
	while (deliveryDeadline.timeIntervalSinceNow > 0) {
		if ([viewer valueForKey:@"activeRefreshOperation"] == nil) break;
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
	}
	[self runMainLoopFor:0.01];
	if (outErrors) *outErrors = refresh.errors ?: @[];
	return refresh;
}

- (nullable MADDocumentPageController *)liveSchedulerWaitForVisiblePageNumber:(NSUInteger)pageNumber
																	   viewer:(MADViewerController *)viewer
																	  timeout:(NSTimeInterval)timeout {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (deadline.timeIntervalSinceNow > 0) {
		id visible = [viewer visiblePageViewController];
		if ([visible isKindOfClass:[MADDocumentPageController class]] &&
			[(MADDocumentPageController *)visible pageNumber] == pageNumber) {
			return (MADDocumentPageController *)visible;
		}
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
	}
	return nil;
}

- (BOOL)liveSchedulerWaitForDrawnPageNumber:(NSUInteger)pageNumber
									  viewer:(MADViewerController *)viewer
						  requiredAggregates:(nullable NSArray<NSString *> *)required
									 timeout:(NSTimeInterval)timeout
							   aggregatesOut:(NSArray<NSString *> * _Nullable * _Nullable)aggregatesOut
									textsOut:(NSArray<NSString *> * _Nullable * _Nullable)textsOut
							 pageControllerOut:(MADDocumentPageController * _Nullable * _Nullable)pageControllerOut {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
		id visible = [viewer visiblePageViewController];
		if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
		MADDocumentPageController *pageController = (MADDocumentPageController *)visible;
		MADReportPageView *pageView = (MADReportPageView *)pageController.documentView;
		MADVisiblePageAggregateScheduler *scheduler = viewer.visiblePageAggregateScheduler;
		if ([pageController pageNumber] != pageNumber || pageView.hasPendingAggregate) continue;
		if (scheduler != nil && !scheduler.idle) continue;
		if (gMADBenchLastDrawnPageNumber != pageNumber) continue;
		NSArray<NSString *> *aggs = gMADBenchLastDrawnAggregateTexts ?: @[];
		NSArray<NSString *> *texts = gMADBenchLastDrawnPageTexts ?: @[];
		if (required.count > 0) {
			BOOL all = YES;
			for (NSString *value in required) {
				if (![aggs containsObject:value] && ![texts containsObject:value]) { all = NO; break; }
			}
			if (!all) continue;
		}
		if (aggregatesOut) *aggregatesOut = aggs;
		if (textsOut) *textsOut = texts;
		if (pageControllerOut) *pageControllerOut = pageController;
		return YES;
	}
	return NO;
}

- (BOOL)liveWaitForReloadIdleViewer:(MADViewerController *)viewer timeout:(NSTimeInterval)timeout {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
		id refreshOperation = [viewer valueForKey:@"activeRefreshOperation"];
		id reloadOperation = [viewer valueForKey:@"activeReloadOperation"];
		if (refreshOperation == nil && reloadOperation == nil) {
			[self runMainLoopFor:0.05];
			return YES;
		}
	}
	return NO;
}

- (void)testStage3E3B4SchedulerLiveAcceptance {
	NSString *sample = NSProcessInfo.processInfo.environment[@"MAD_3E3B4_SCHED_SAMPLE"];
	if (sample.length == 0) { XCTSkip(@"Set MAD_3E3B4_SCHED_SAMPLE to a staged fixture name."); }
	NSString *tag = NSProcessInfo.processInfo.environment[@"MAD_3E3B4_SCHED_TAG"] ?: @"run";
	NSString *scenario = NSProcessInfo.processInfo.environment[@"MAD_3E3B4_SCHED_SCENARIO"] ?: @"full";
	BOOL syncMode = [NSProcessInfo.processInfo.environment[@"MAD_3E3B4_SCHED_SYNC"] boolValue];
	NSURL *group = [[NSFileManager defaultManager]
		containerURLForSecurityApplicationGroupIdentifier:@"group.everydayapps.mad.local"];
	NSURL *directory = [[group URLByAppendingPathComponent:@"Documents" isDirectory:YES]
		URLByAppendingPathComponent:@"MADUX3LiveEmployees" isDirectory:YES];
	NSURL *sourceDocumentURL = [directory URLByAppendingPathComponent:[sample stringByAppendingString:@".mad"]];
	if (![[NSFileManager defaultManager] fileExistsAtPath:sourceDocumentURL.path]) {
		XCTSkip(@"Stage the fixture in the app-group Documents/MADUX3LiveEmployees directory.");
	}
	// Work on a fresh same-directory copy: the document cache namespace is keyed
	// by the full path, so every run gets a clean publication and no result from
	// an earlier run can be mistaken for this run's generation.
	NSString *token = [[NSUUID UUID].UUIDString substringToIndex:8].lowercaseString;
	NSURL *madURL = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat:@"ux3b4-%@-%@-%@.mad", sample, tag, token]];
	NSError *copyError = nil;
	XCTAssertTrue([[NSFileManager defaultManager] copyItemAtURL:sourceDocumentURL toURL:madURL error:&copyError],
				  @"copy fixture: %@", copyError);
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	XCTAssertTrue([self liveOpenDocument:document], @"open failed");
	MADViewerController *viewer = [self liveSchedulerViewerForDocument:document];
	MADVisiblePageAggregateScheduler *scheduler = viewer.visiblePageAggregateScheduler;
	XCTAssertNotNil(scheduler, @"Viewer configured a visible-page scheduler");
	NSMutableArray<NSDictionary *> *deliveries = [NSMutableArray array];
	if (scheduler != nil) {
		MADVisiblePageAggregateDeliveryBlock viewerDelivery = scheduler.deliveryHandler;
		scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
			[deliveries addObject:@{
				@"t": @([NSProcessInfo processInfo].systemUptime * 1000.0),
				@"page": @(pageIndex),
				@"key": [(id)key description] ?: @"",
				@"value": value != nil ? [value description] : @"",
				@"error": error != nil ? error.localizedDescription : @"",
				@"accepted": @(accepted),
			}];
			if (viewerDelivery != nil) viewerDelivery(pageIndex, key, value, error, accepted);
		};
	}
	if (syncMode) {
		document.visiblePageAggregateScheduler = nil;
		scheduler = nil;
	}
	NSArray<NSError *> *errors = nil;
	double refreshStart = MADLiveUptimeMs();
	MADOperationRefreshReload *refresh = [self liveSchedulerRefreshDocument:document viewer:viewer
																   timeout:240.0 errorsOut:&errors];
	double refreshMs = MADLiveUptimeMs() - refreshStart;
	XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"refresh failed: %@", errors);
	XCTAssertEqual(errors.count, (NSUInteger)0);
	XCTAssertTrue(document.resultVerified, @"result verified");
	[self liveWaitForPages:viewer timeout:180.0];
	NSUInteger rows = document.currentResult.numberOfRows;
	NSUInteger pages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
	NSString *generation = [document.currentResult.identifier copy];
	XCTAssertGreaterThan(pages, (NSUInteger)1000);
	NSString *amountKey = nil, *quantityKey = nil;
	for (NSString *key in document.currentResult.columnKeys) {
		if ([key rangeOfString:@"amount"].location != NSNotFound) amountKey = key;
		if ([key rangeOfString:@"quantity"].location != NSNotFound) quantityKey = key;
	}
	NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:@{
		@"sample": sample, @"tag": tag, @"scenario": scenario, @"syncMode": @(syncMode),
		@"rows": @(rows), @"pages": @(pages), @"refreshMs": @(refreshMs),
		@"generation": generation ?: @"",
		@"resultVerified": @(document.resultVerified),
		@"hasUnsavedChanges": @(document.hasUnsavedChanges),
		@"staleForQueryChange": @(document.isCurrentResultStaleForQueryChange),
		@"schedulerPresent": @(scheduler != nil),
		@"platform": @"iOS Simulator (not physical device)",
		@"simulatorDevice": NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: @"unknown",
	}];
	NSLog(@"UX3B4 ACCEPT %@ %@ opened rows=%lu pages=%lu refresh=%.1fms generation=%@ verified=%d unsaved=%d stale=%d scheduler=%d",
		  scenario, tag, (unsigned long)rows, (unsigned long)pages, refreshMs, generation,
		  document.resultVerified ? 1 : 0, document.hasUnsavedChanges ? 1 : 0,
		  document.isCurrentResultStaleForQueryChange ? 1 : 0, scheduler != nil ? 1 : 0);

	if ([scenario isEqualToString:@"unsaved_sync"]) {
		[document updateChangeCount:UIDocumentChangeDone];
		XCTAssertTrue(document.hasUnsavedChanges, @"the document is dirty for the synchronous ineligible path");
		NSUInteger targetPage = pages - 1;
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		double startMs = MADLiveUptimeMs();
		NSNumber *drawCountBefore = @(gMADBenchDrawnPageNumbers.count);
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		MADDocumentPageController *pageController = [self liveSchedulerWaitForVisiblePageNumber:targetPage + 1 viewer:viewer timeout:5.0];
		BOOL sawPending = NO;
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (deadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			MADReportPageView *pageView = (MADReportPageView *)pageController.documentView;
			if (pageView.hasPendingAggregate) sawPending = YES;
			if (!pageView.hasPendingAggregate &&
				gMADBenchLastDrawnPageNumber == targetPage + 1 &&
				gMADBenchLastDrawnPageTexts.count > 0 &&
				(gMADBenchDrawnPageNumbers.count > drawCountBefore.unsignedIntegerValue || pageView.renderError != nil)) {
				break;
			}
		}
		double settleMs = MADLiveUptimeMs() - startMs;
		NSArray<NSString *> *texts = gMADBenchLastDrawnPageTexts ?: @[];
		NSArray<NSString *> *aggTexts = gMADBenchLastDrawnAggregateTexts ?: @[];
		XCTAssertTrue(moved, @"final page navigation (unsaved)");
		XCTAssertFalse(sawPending, @"unverified/dirty ineligible document must not show a pending placeholder");
		XCTAssertEqual(scheduler != nil ? scheduler.totalEvaluationCount : 0, 0u, @"no async evaluation for dirty document");
		XCTAssertTrue([aggTexts containsObject:@"83728901.1800"], @"unsaved sync rendered report total: %@", aggTexts);
		XCTAssertTrue([aggTexts containsObject:@"1307605.3600"], @"unsaved sync rendered group total: %@", aggTexts);
		XCTAssertFalse([texts containsObject:@"Calculating…"], @"sync ineligible page has no pending text");
		result[@"unsavedSync"] = @{
			@"hasUnsavedChanges": @(document.hasUnsavedChanges), @"moved": @(moved),
			@"sawPending": @(sawPending), @"settleMs": @(settleMs),
			@"aggregateTexts": aggTexts,
			@"schedulerEvaluations": @(scheduler != nil ? scheduler.totalEvaluationCount : 0),
			@"finalPageNumber": @([pageController pageNumber]),
			@"finalSliderIndex": @([(MADPageSlider *)viewer.pageSlider currentPageIndex]),
		};
		NSData *png = MAD3E3B4SchedulerPNG(viewer.view);
		if (png != nil) [png writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-unsaved-sync.png", tag]] atomically:YES];
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
	}

	if ([scenario isEqualToString:@"sync_baseline"]) {
		NSUInteger targetPage = pages - 1;
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		double startMs = MADLiveUptimeMs();
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		MADDocumentPageController *pageController = [self liveSchedulerWaitForVisiblePageNumber:targetPage + 1 viewer:viewer timeout:5.0];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (deadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			if (pageController != nil && gMADBenchLastDrawnPageNumber == targetPage + 1 &&
				gMADBenchLastDrawnPageTexts.count > 0 &&
				gMADBenchLastDrawnAggregateTexts.count > 0) break;
		}
		double settleMs = MADLiveUptimeMs() - startMs;
		NSArray<NSString *> *aggTexts = gMADBenchLastDrawnAggregateTexts ?: @[];
		NSArray<NSString *> *texts = gMADBenchLastDrawnPageTexts ?: @[];
		XCTAssertTrue(moved);
		XCTAssertEqual(scheduler != nil ? scheduler.totalEvaluationCount : 0, 0u);
		XCTAssertTrue([aggTexts containsObject:@"83728901.1800"], @"sync baseline report total: %@", aggTexts);
		XCTAssertTrue([aggTexts containsObject:@"1307605.3600"], @"sync baseline group total: %@", aggTexts);
		XCTAssertFalse([texts containsObject:@"Calculating…"]);
		result[@"syncBaseline"] = @{
			@"moved": @(moved), @"settleMs": @(settleMs),
			@"drawDurationMs": MADBenchLatencyStatsDetailed(gMADBenchDrawnDurationsMs ?: @[]),
			@"finalPageNumber": @([pageController pageNumber]),
			@"finalSliderIndex": @([(MADPageSlider *)viewer.pageSlider currentPageIndex]),
			@"aggregateTexts": aggTexts,
			@"schedulerPresent": @(scheduler != nil),
		};
		NSData *png = MAD3E3B4SchedulerPNG(viewer.view);
		if (png != nil) [png writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-sync-baseline.png", tag]] atomically:YES];
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		[self liveCloseDocument:document];
		[[NSFileManager defaultManager] removeItemAtURL:madURL error:NULL];
		NSURL *out = [directory URLByAppendingPathComponent:[NSString stringWithFormat:@"ux3b4-accept-%@.plist", tag]];
		XCTAssertTrue([result writeToFile:out.path atomically:YES]);
		return;
	}

	if ([scenario isEqualToString:@"full"]) {
		// Page 1 header aggregate (sched_stress): observe pending, placeholder and
		// completed value before navigating to the final footer/page aggregates.
		MADDocumentPageController *pageOne = nil;
		double headerStart = MADLiveUptimeMs();
		NSDate *hDeadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
		BOOL headerSawPending = NO;
		double headerPendingMs = -1;
		NSArray<NSString *> *headerPendingTexts = nil;
		NSString *headerPendingAccessibility = nil;
		NSData *headerPendingPNG = nil;
		while (hDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageOne = (MADDocumentPageController *)visible;
			if ([pageOne pageNumber] != 1) continue;
			MADReportPageView *view = (MADReportPageView *)pageOne.documentView;
			if (view.hasPendingAggregate && !headerSawPending) {
				headerSawPending = YES;
				headerPendingMs = MADLiveUptimeMs() - headerStart;
				headerPendingAccessibility = [pageOne accessibilityPageContent];
				headerPendingTexts = MAD3E3B4SchedulerPageTexts([pageOne printPageRenderer], 0);
				headerPendingPNG = MAD3E3B4SchedulerPNG(viewer.view);
				break;
			}
			if (headerPendingTexts != nil) break;
			if (!view.hasPendingAggregate && MAD3E3B4AggregateTexts([pageOne printPageRenderer], 0).count > 0) break;
		}
		NSDate *hDone = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (hDone.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageOne = (MADDocumentPageController *)visible;
			MADReportPageView *view = (MADReportPageView *)pageOne.documentView;
			if ([pageOne pageNumber] == 1 && !view.hasPendingAggregate &&
				[MAD3E3B4AggregateTexts([pageOne printPageRenderer], 0) containsObject:@"83728901.1800"]) break;
		}
		NSArray<NSString *> *headerFinalAggregates = MAD3E3B4AggregateTexts([pageOne printPageRenderer], 0);
		NSData *headerFinalPNG = MAD3E3B4SchedulerPNG(viewer.view);
		XCTAssertTrue(headerSawPending, @"page-one header aggregate must enter pending feedback");
		XCTAssertTrue([headerPendingTexts containsObject:@"Calculating…"], @"page-one pending placeholder: %@", headerPendingTexts);
		XCTAssertEqualObjects(headerPendingAccessibility, @"Calculating…");
		XCTAssertTrue([headerFinalAggregates containsObject:@"83728901.1800"], @"page-one completed aggregate: %@", headerFinalAggregates);
		if (headerPendingPNG != nil) [headerPendingPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-header-pending.png", tag]] atomically:YES];
		if (headerFinalPNG != nil) [headerFinalPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-header-final.png", tag]] atomically:YES];
		result[@"pageOneHeader"] = @{
			@"sawPending": @(headerSawPending), @"firstPendingMs": @(headerPendingMs),
			@"pendingTexts": headerPendingTexts ?: @[], @"finalAggregates": headerFinalAggregates,
			@"finalPageNumber": @([pageOne pageNumber]),
			@"schedulerEvaluationsAtHeader": @(scheduler.totalEvaluationCount),
		};
		// Final page: uncached nested-group and report aggregates.  Enable draw
		// call recording so the matched sync baseline and scrub can be compared.
		MADBenchResetVisibilityRecorders();
		Method originalDraw = class_getInstanceMethod([MADReportPageView class], @selector(drawRect:));
		Method replacementDraw = class_getInstanceMethod([MADReportPageView class], @selector(madbench_drawRect:));
		BOOL drawSwizzled = NO;
		if (originalDraw != NULL && replacementDraw != NULL) {
			method_exchangeImplementations(originalDraw, replacementDraw);
			drawSwizzled = YES;
		}
		MADDocumentPageController *pageController = nil;
		MADReportPageView *pageView = nil;
		NSUInteger targetPage = pages - 1;
		NSMutableArray<NSNumber *> *heartbeats = [NSMutableArray array];
		NSTimer *heartbeat = [NSTimer timerWithTimeInterval:0.01 repeats:YES block:^(NSTimer * __unused timer) {
			[heartbeats addObject:@(MADLiveUptimeMs())];
		}];
		[[NSRunLoop mainRunLoop] addTimer:heartbeat forMode:NSRunLoopCommonModes];
		double cpuStart = MADLiveProcessCPUSeconds();
		double threadStart = MADLiveThreadCPUSeconds();
		double footprintBefore = MADLivePhysFootprintMB();
		double navStart = MADLiveUptimeMs();
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		double navCallMs = MADLiveUptimeMs() - navStart;
		BOOL sawPending = NO;
		double firstPendingMs = -1;
		NSString *pendingAccessibility = nil;
		NSArray<NSString *> *pendingTexts = nil;
		NSData *pendingPNG = nil;
		double navDeadlineMs = MADLiveUptimeMs() + 10000.0;
		while (MADLiveUptimeMs() < navDeadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageController = (MADDocumentPageController *)visible;
			pageView = (MADReportPageView *)pageController.documentView;
			if ([pageController pageNumber] == targetPage + 1 && pageView.hasPendingAggregate) {
				sawPending = YES;
				firstPendingMs = MADLiveUptimeMs() - navStart;
				pendingAccessibility = [pageController accessibilityPageContent];
				pendingTexts = MAD3E3B4SchedulerPageTexts([pageController printPageRenderer], targetPage);
				pendingPNG = MAD3E3B4SchedulerPNG(viewer.view);
				break;
			}
		}
		// While the visible page is genuinely pending, independent exports and a
		// thumbnail render must receive complete synchronous values, never the
		// pending placeholder.
		NSDictionary *pendingExportInfo = @{};
		NSMutableDictionary *formatterDiag = [NSMutableDictionary dictionary];
		if (sawPending) {
			MADReportFormatter *liveFormatter = document.reportFormatter;
			formatterDiag[@"before"] = @{
				@"pages": @(liveFormatter.numberOfPages),
				@"layoutSize": NSStringFromCGSize(liveFormatter.page.layoutSize),
				@"margins": NSStringFromUIEdgeInsets(liveFormatter.page.margins),
				@"override": liveFormatter.overrideIdentifier ?: @"",
			};
			NSURL *exportURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
				[NSString stringWithFormat:@"ux3b4-pending-%@.report.json", tag]]];
			NSError *exportError = nil;
			BOOL exported = [[[MADReportExporterJSONReport alloc] init] exportDocument:document
																				 toURL:exportURL
																			   options:MADReportExportOptionsDeterministic
																				 error:&exportError];
			formatterDiag[@"afterJSON"] = @{
				@"pages": @(document.reportFormatter.numberOfPages),
				@"layoutSize": NSStringFromCGSize(document.reportFormatter.page.layoutSize),
				@"margins": NSStringFromUIEdgeInsets(document.reportFormatter.page.margins),
				@"override": document.reportFormatter.overrideIdentifier ?: @"",
			};
			NSData *jsonData = exported ? [NSData dataWithContentsOfURL:exportURL] : nil;
			NSString *jsonText = jsonData != nil ? [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding] : @"";
			BOOL jsonHasPending = [jsonText containsString:@"Calculating…"];
			BOOL jsonHasTotals = [jsonText containsString:@"83728901.1800"] && [jsonText containsString:@"1307605.3600"] &&
				[jsonText containsString:@"262217.2500"];
			NSURL *htmlURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
				[NSString stringWithFormat:@"ux3b4-pending-%@.html", tag]]];
			NSError *htmlError = nil;
			BOOL htmlExported = [[[MADReportExporterHTML alloc] init] exportDocument:document
																			   toURL:htmlURL
																			 options:MADReportExportOptionsDeterministic
																			   error:&htmlError];
			formatterDiag[@"afterHTML"] = @{
				@"pages": @(document.reportFormatter.numberOfPages),
				@"layoutSize": NSStringFromCGSize(document.reportFormatter.page.layoutSize),
				@"margins": NSStringFromUIEdgeInsets(document.reportFormatter.page.margins),
				@"override": document.reportFormatter.overrideIdentifier ?: @"",
			};
			NSString *htmlText = htmlExported ? [[NSString alloc] initWithData:[NSData dataWithContentsOfURL:htmlURL] encoding:NSUTF8StringEncoding] : @"";
			BOOL htmlHasPending = [htmlText containsString:@"Calculating…"];
			BOOL htmlHasTotals = [htmlText containsString:@"83728901.1800"] && [htmlText containsString:@"1307605.3600"];
			// Thumbnail/print use independent renderers outside the visible-page
			// deferral, so they must compute complete synchronous values and must
			// not alter the visible page view's shared renderer.
			MADPrintPageRenderer *thumbnailRenderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
			MADImageThumbnail *pendingThumb = [MADImageThumbnail newImageThumbnailWithRenderer:thumbnailRenderer];
			MADPrintPageRenderer *printProbe = [[MADPrintPageRenderer alloc] initWithDataSource:document];
			CGRect paperRect = CGRectMake(0, 0, document.paperSize.width, document.paperSize.height);
			NSError *printError = nil;
			MADReportPageRepresentation *printPage = [printProbe buildPageAtIndex:targetPage
																		  context:NULL
																	 inPageRect:paperRect
																		  error:&printError];
			NSArray<NSString *> *printTexts = MAD3E3B4SchedulerTextsForSections(MADUxB1PageSections(printPage));
			MADReportPageRepresentation *printFirstPage = [printProbe buildPageAtIndex:0
																				context:NULL
																		   inPageRect:paperRect
																				error:&printError];
			NSArray<NSString *> *printFirstTexts = MAD3E3B4SchedulerTextsForSections(MADUxB1PageSections(printFirstPage));
			BOOL thumbHasPending = [printTexts containsObject:@"Calculating…"] ||
				[printFirstTexts containsObject:@"Calculating…"];
			XCTAssertTrue(exported && jsonData != nil, @"pending-time JSON export failed: %@", exportError);
			XCTAssertFalse(jsonHasPending, @"JSON export must not contain the pending placeholder");
			XCTAssertTrue(jsonHasTotals, @"pending-time JSON export missed complete aggregate values");
			XCTAssertTrue(htmlExported && htmlText != nil, @"pending-time HTML export failed: %@", htmlError);
			XCTAssertFalse(htmlHasPending, @"HTML export must not contain the pending placeholder");
			XCTAssertTrue(htmlHasTotals, @"pending-time HTML export missed complete aggregate values");
			XCTAssertNotNil(pendingThumb, @"thumbnail render during pending returned an image");
			XCTAssertNil(printError, @"print page build during pending failed: %@", printError);
			XCTAssertFalse(thumbHasPending, @"print/thumbnail renderer must not contain pending placeholder");
			XCTAssertTrue([printTexts containsObject:@"83728901.1800"] &&
						 [printTexts containsObject:@"1307605.3600"],
						 @"print page during pending must contain complete aggregate values");
			pendingExportInfo = @{
				@"jsonExported": @(exported), @"jsonHasPending": @(jsonHasPending), @"jsonHasTotals": @(jsonHasTotals),
				@"htmlExported": @(htmlExported), @"htmlHasPending": @(htmlHasPending), @"htmlHasTotals": @(htmlHasTotals),
				@"thumbnailNonNil": @(pendingThumb != nil), @"printHasPending": @(thumbHasPending),
				@"printTextCount": @(printTexts.count), @"printError": printError ? printError.localizedDescription : @"",
				@"printTail": [printTexts count] > 30 ? [printTexts subarrayWithRange:NSMakeRange(printTexts.count - 30, 30)] : printTexts,
				@"printFirstTail": [printFirstTexts count] > 20 ? [printFirstTexts subarrayWithRange:NSMakeRange(printFirstTexts.count - 20, 20)] : printFirstTexts,
				@"formatterState": formatterDiag,
			};
		}
		// Settle: no pending placeholder; every aggregate value present.
		NSArray<NSString *> *finalTexts = nil;
		NSArray<NSString *> *aggregateTexts = nil;
		NSData *finalPNG = nil;
		double settleMs = -1;
		NSDate *settleDeadline = [NSDate dateWithTimeIntervalSinceNow:25.0];
		while (settleDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageController = (MADDocumentPageController *)visible;
			pageView = (MADReportPageView *)pageController.documentView;
			if ((scheduler != nil && !scheduler.idle) || pageView.hasPendingAggregate) continue;
			if ([pageController pageNumber] != targetPage + 1) continue;
			// Inspect the representation captured by the actual page-view draw, not
			// the shared renderer later, which page-one's thumbnail regeneration may
			// replace with page 0.
			if (gMADBenchLastDrawnPageNumber != targetPage + 1) continue;
			NSArray<NSString *> *texts = gMADBenchLastDrawnPageTexts;
			NSArray<NSString *> *aggs = gMADBenchLastDrawnAggregateTexts;
			if (aggs.count >= 13 && ![texts containsObject:@"Calculating…"]) {
				finalTexts = texts;
				aggregateTexts = aggs;
				finalPNG = MAD3E3B4SchedulerPNG(viewer.view);
				settleMs = MADLiveUptimeMs() - navStart;
				break;
			}
		}
		[heartbeat invalidate];
		double cpuEnd = MADLiveProcessCPUSeconds();
		double threadEnd = MADLiveThreadCPUSeconds();
		double footprintAfter = MADLivePhysFootprintMB();
		NSArray<NSNumber *> *drawnPages = [gMADBenchDrawnPageNumbers copy] ?: @[];
		NSArray<NSNumber *> *drawnTimes = [gMADBenchDrawnTimesMs copy] ?: @[];
		NSUInteger finalPageDraws = 0;
		for (NSNumber *drawn in drawnPages) {
			if (drawn.unsignedIntegerValue == targetPage + 1) finalPageDraws++;
		}
		NSUInteger lastDrawnPageNumber = gMADBenchLastDrawnPageNumber;
		NSArray<NSString *> *lastCapturedTexts = gMADBenchLastDrawnPageTexts;
		NSArray<NSString *> *lastCapturedAggregates = gMADBenchLastDrawnAggregateTexts;
		if (drawSwizzled) method_exchangeImplementations(replacementDraw, originalDraw);
		MADBenchClearVisibilityRecorders();
		NSMutableArray<NSNumber *> *gaps = [NSMutableArray array];
		for (NSUInteger i = 1; i < heartbeats.count; i++) {
			[gaps addObject:@(heartbeats[i].doubleValue - heartbeats[i - 1].doubleValue)];
		}
		NSDictionary *gapStats = MADBenchLatencyStatsDetailed(gaps);
		XCTAssertTrue(moved, @"move to final page");
		XCTAssertTrue(sawPending, @"final page must show pending feedback");
		XCTAssertEqualObjects(pendingAccessibility, @"Calculating…");
		XCTAssertTrue([pendingTexts containsObject:@"Calculating…"], @"pending page texts: %@", pendingTexts);
		XCTAssertTrue([pendingTexts containsObject:@"20314.8000"], @"synchronous page aggregate visible while others pending");
		XCTAssertNotNil(finalTexts, @"final page did not settle");
		XCTAssertFalse([finalTexts containsObject:@"Calculating…"], @"final page retains a pending placeholder");
		XCTAssertNil(pageView.renderError, @"final page render error: %@", pageView.renderError);
		XCTAssertFalse(pageView.hasPendingAggregate, @"final page reported pending after settlement");
		XCTAssertEqual([pageController pageNumber], targetPage + 1);
		XCTAssertEqual([(MADPageSlider *)viewer.pageSlider currentPageIndex], targetPage);
		XCTAssertNotEqualObjects([pageController accessibilityPageContent], @"Calculating…");
		// Independent expected multiset for sched_stress's final page.
		NSArray<NSString *> *expectedAggregates = @[
			@"262217.2500", @"456.0300", @"1307605.3600", @"5181",
			@"20314.8000", @"20314.8000",
			@"83728901.1800", @"83728901.1800", @"252.4974", @"1.0000", @"899.9100", @"331603.0000", @"1658015",
		];
		XCTAssertEqualObjects([aggregateTexts sortedArrayUsingSelector:@selector(compare:)],
							  [expectedAggregates sortedArrayUsingSelector:@selector(compare:)],
							  @"rendered aggregates must match the independent oracle multiset: %@", aggregateTexts);
		// Underlying exact values (display rounds AVG to the declared field scale).
		NSMutableDictionary<NSString *, id> *exactAggregates = [NSMutableDictionary dictionary];
		NSError *exactError = nil;
		if (amountKey != nil) {
			id v = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeSum groupBy:MTAggregateGroupByTypeReport error:&exactError];
			if (v != nil) exactAggregates[@"report_sum_amount"] = [v description];
			v = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMean groupBy:MTAggregateGroupByTypeReport error:&exactError];
			if (v != nil) exactAggregates[@"report_mean_amount"] = [v description];
			v = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMin groupBy:MTAggregateGroupByTypeReport error:&exactError];
			if (v != nil) exactAggregates[@"report_min_amount"] = [v description];
			v = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMax groupBy:MTAggregateGroupByTypeReport error:&exactError];
			if (v != nil) exactAggregates[@"report_max_amount"] = [v description];
			v = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeCount groupBy:MTAggregateGroupByTypeReport error:&exactError];
			if (v != nil) exactAggregates[@"report_count_amount"] = [v description];
			v = [document dataForRows:@[] column:amountKey groups:@[ @"R63" ] function:MTAggregateFunctionTypeSum groupBy:MTAggregateGroupByTypeSection error:&exactError];
			if (v != nil) exactAggregates[@"group1_sum_amount"] = [v description];
			v = [document dataForRows:@[] column:amountKey groups:@[ @"R63", @9 ] function:MTAggregateFunctionTypeSum groupBy:MTAggregateGroupByTypeSection error:&exactError];
			if (v != nil) exactAggregates[@"group2_sum_amount"] = [v description];
			v = [document dataForRows:@[] column:amountKey groups:@[ @"R63", @9 ] function:MTAggregateFunctionTypeMean groupBy:MTAggregateGroupByTypeSection error:&exactError];
			if (v != nil) exactAggregates[@"group2_mean_amount"] = [v description];
		}
		if (quantityKey != nil) {
			id v = [document dataForRows:@[] column:quantityKey groups:@[] function:MTAggregateFunctionTypeSum groupBy:MTAggregateGroupByTypeReport error:&exactError];
			if (v != nil) exactAggregates[@"report_sum_quantity"] = [v description];
			v = [document dataForRows:@[] column:quantityKey groups:@[ @"R63" ] function:MTAggregateFunctionTypeCount groupBy:MTAggregateGroupByTypeSection error:&exactError];
			if (v != nil) exactAggregates[@"group1_count_quantity"] = [v description];
		}
		XCTAssertEqualObjects(exactAggregates[@"report_sum_amount"], @"83728901.18");
		XCTAssertEqualObjects(exactAggregates[@"report_mean_amount"], @"252.497418");
		XCTAssertEqualObjects(exactAggregates[@"report_min_amount"], @"1");
		XCTAssertEqualObjects(exactAggregates[@"report_max_amount"], @"899.91");
		XCTAssertEqualObjects(exactAggregates[@"report_count_amount"], @"331603");
		XCTAssertEqualObjects(exactAggregates[@"report_sum_quantity"], @"1658015");
		XCTAssertEqualObjects(exactAggregates[@"group1_sum_amount"], @"1307605.36");
		XCTAssertEqualObjects(exactAggregates[@"group1_count_quantity"], @"5181");
		XCTAssertEqualObjects(exactAggregates[@"group2_sum_amount"], @"262217.25");
		XCTAssertEqualObjects(exactAggregates[@"group2_mean_amount"], @"456.03");
		XCTAssertFalse(scheduler.lastEvaluationRanOnMainThread);
		XCTAssertTrue([scheduler.lastWorkerQueueLabel containsString:@"visible-page-aggregate"]);
		XCTAssertEqual(scheduler.discardedDeliveryCount, 0u, @"an offscreen/adjacent draw must not discard the visible page's work");
		if (pendingPNG != nil) [pendingPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-final-pending.png", tag]] atomically:YES];
		if (finalPNG != nil) [finalPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-final-settled.png", tag]] atomically:YES];
		result[@"finalPage"] = @{
			@"targetPage": @(targetPage), @"navCallMs": @(navCallMs),
			@"sawPending": @(sawPending), @"firstPendingMs": @(firstPendingMs),
			@"pendingAccessibility": pendingAccessibility ?: @"",
			@"pendingTexts": pendingTexts ?: @[],
			@"settleMs": @(settleMs), @"aggregateTexts": aggregateTexts ?: @[],
			@"exactAggregates": exactAggregates,
			@"finalTextCount": @(finalTexts.count),
			@"drawnPages": drawnPages,
			@"drawnTimes": drawnTimes,
			@"finalPageDraws": @(finalPageDraws),
			@"lastDrawnPageNumber": @(lastDrawnPageNumber),
			@"lastCapturedTextCount": @(lastCapturedTexts.count),
			@"lastCapturedAggregateCount": @(lastCapturedAggregates.count),
			@"lastCapturedAggregates": lastCapturedAggregates ?: @[],
			@"lastCapturedHasCalculating": @([lastCapturedTexts containsObject:@"Calculating…"]),
			@"lastCapturedTail": lastCapturedTexts.count > 25 ? [lastCapturedTexts subarrayWithRange:NSMakeRange(lastCapturedTexts.count - 25, 25)] : lastCapturedTexts ?: @[],
			@"finalPageNumber": @([pageController pageNumber]),
			@"finalSliderIndex": @([(MADPageSlider *)viewer.pageSlider currentPageIndex]),
			@"finalAccessibility": [pageController accessibilityPageContent] ?: @"",
			@"pendingExports": pendingExportInfo,
			@"heartbeats": @{
				@"count": @(heartbeats.count),
				@"maxGapMs": gapStats[@"worstMs"] ?: @0,
				@"p95GapMs": gapStats[@"p95Ms"] ?: @0,
				@"p50GapMs": gapStats[@"p50Ms"] ?: @0,
			},
			@"cpuSeconds": @{
				@"process": @(cpuEnd > 0 && cpuStart > 0 ? cpuEnd - cpuStart : -1),
				@"mainThread": @(threadStart > 0 && threadEnd > 0 ? threadEnd - threadStart : -1),
			},
			@"footprintMB": @{ @"before": @(footprintBefore), @"after": @(footprintAfter),
				@"peak": @(gMADBenchPeakFootprintMB) },
		};
		result[@"scheduler"] = @{
			@"totalEvaluations": @(scheduler.totalEvaluationCount),
			@"completedEvaluations": @(scheduler.completedEvaluationCount),
			@"acceptedDeliveries": @(scheduler.acceptedDeliveryCount),
			@"discardedDeliveries": @(scheduler.discardedDeliveryCount),
			@"peakPendingKeys": @(scheduler.peakPendingKeyCount),
			@"cachedValues": @(scheduler.cachedValueCount),
			@"lastWorkerMainThread": @(scheduler.lastEvaluationRanOnMainThread),
			@"workerQueueLabel": scheduler.lastWorkerQueueLabel ?: @"",
			@"idle": @(scheduler.idle),
		};
		result[@"deliveries"] = deliveries;
	}

	if ([scenario isEqualToString:@"nav_scrub"]) {
		// agg_both: page 1 has no aggregate; the final page has group + report sums.
		NSUInteger targetPage = pages - 1;
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		MADDocumentPageController *pageController = nil;
		MADReportPageView *pageView = nil;
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		double deadlineMs = MADLiveUptimeMs() + 10000.0;
		BOOL sawPending = NO;
		while (MADLiveUptimeMs() < deadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageController = (MADDocumentPageController *)visible;
			pageView = (MADReportPageView *)pageController.documentView;
			if ([pageController pageNumber] == targetPage + 1 && pageView.hasPendingAggregate) { sawPending = YES; break; }
		}
		XCTAssertTrue(moved && sawPending, @"final page pending before navigating away");
		NSUInteger evalBeforeAway = scheduler.totalEvaluationCount;
		double navAwayStart = MADLiveUptimeMs();
		BOOL movedAway = [viewer goToPageNumberText:@"1"];
		double navAwayMs = MADLiveUptimeMs() - navAwayStart;
		XCTAssertTrue(movedAway);
		// Wait for the stale in-flight completion to be delivered and rejected.
		NSDate *staleDeadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (staleDeadline.timeIntervalSinceNow > 0 && scheduler.discardedDeliveryCount == 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
		}
		XCTAssertGreaterThanOrEqual(scheduler.discardedDeliveryCount, (NSUInteger)1, @"stale final-page completion discarded");
		XCTAssertGreaterThanOrEqual(scheduler.totalEvaluationCount, evalBeforeAway, @"final-page evaluation ran");
		MADDocumentPageController *awayController = [self liveSchedulerWaitForVisiblePageNumber:1 viewer:viewer timeout:3.0];
		XCTAssertNotNil(awayController);
		XCTAssertEqual([(MADPageSlider *)viewer.pageSlider currentPageIndex], (NSUInteger)0);
		// Before-completion stale value must not have been cached; navigating to the
		// final page after the stale completion runs again and settles correctly.
		NSUInteger evalAfterStale = scheduler.totalEvaluationCount;
		BOOL movedBack = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		XCTAssertTrue(movedBack);
		deadlineMs = MADLiveUptimeMs() + 15000.0;
		BOOL settledFinal = NO;
		while (MADLiveUptimeMs() < deadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageController = (MADDocumentPageController *)visible;
			pageView = (MADReportPageView *)pageController.documentView;
			if ([pageController pageNumber] != targetPage + 1 || pageView.hasPendingAggregate || !scheduler.idle) continue;
			if (gMADBenchLastDrawnPageNumber != targetPage + 1) continue;
			NSArray<NSString *> *aggs = gMADBenchLastDrawnAggregateTexts ?: @[];
			if ([aggs containsObject:@"1307605.3600"] && [aggs containsObject:@"83728901.1800"]) { settledFinal = YES; break; }
		}
		XCTAssertTrue(settledFinal, @"final page settles after navigating back");
		NSUInteger evalAfterFinal = scheduler.totalEvaluationCount;
		XCTAssertGreaterThan(evalAfterFinal, evalAfterStale, @"stale cached value was not reused");
		// After completion: away and back must be an immediate cache hit (no new evaluation).
		XCTAssertTrue([viewer goToPageNumberText:@"1"]);
		[self runMainLoopFor:0.05];
		NSUInteger evalBeforeReturn = scheduler.totalEvaluationCount;
		BOOL returnedToFinal = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		XCTAssertTrue(returnedToFinal);
		[self runMainLoopFor:0.05];
		pageController = [self liveSchedulerWaitForVisiblePageNumber:targetPage + 1 viewer:viewer timeout:5.0];
		XCTAssertNotNil(pageController);
		NSDate *cachedDeadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
		NSArray<NSString *> *cachedAggs = @[];
		while (cachedDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			if (gMADBenchLastDrawnPageNumber == targetPage + 1) {
				cachedAggs = gMADBenchLastDrawnAggregateTexts ?: @[];
				if ([cachedAggs containsObject:@"83728901.1800"] && [cachedAggs containsObject:@"1307605.3600"]) break;
			}
		}
		XCTAssertEqual(scheduler.totalEvaluationCount, evalBeforeReturn, @"after completion, returning to the page must reuse the cache");
		XCTAssertTrue([cachedAggs containsObject:@"83728901.1800"] && [cachedAggs containsObject:@"1307605.3600"], @"%@", cachedAggs);
		// Near-end/reverse scrubs: drive real slider value-change events; the final
		// page must settle with the exact values and no stuck pending state.
		id slider = viewer.pageSlider;
		id track = [slider valueForKey:@"slider"];
		NSMutableArray<NSNumber *> *trajectory = [NSMutableArray array];
		NSUInteger p = pages;
		NSArray<NSNumber *> *sequence = @[
			@(p - 1), @(p - 2), @(p - 3), @(p - 1), @(p - 5), @(p - 1),
			@(p - 10), @(p - 2), @(p - 1), @(p - 20), @(p - 1),
		];
		for (NSNumber *indexNumber in sequence) {
			NSUInteger index = MIN(indexNumber.unsignedIntegerValue, p - 1);
			float value = [MADPageSlider sliderValueForPageIndex:index numberOfPages:p];
			[track setValue:@(value) forKey:@"value"];
			[track sendActionsForControlEvents:UIControlEventValueChanged];
			[trajectory addObject:@(index)];
			[self runMainLoopFor:0.015];
		}
		[track sendActionsForControlEvents:UIControlEventTouchUpInside];
		deadlineMs = MADLiveUptimeMs() + 15000.0;
		BOOL scrubSettled = NO;
		while (MADLiveUptimeMs() < deadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageController = (MADDocumentPageController *)visible;
			pageView = (MADReportPageView *)pageController.documentView;
			if ([pageController pageNumber] != p || pageView.hasPendingAggregate || !scheduler.idle) continue;
			if ([pageController pageNumber] == p && [(MADPageSlider *)viewer.pageSlider currentPageIndex] == p - 1) {
				if (gMADBenchLastDrawnPageNumber != p) continue;
				NSArray<NSString *> *aggs = gMADBenchLastDrawnAggregateTexts ?: @[];
				if ([aggs containsObject:@"83728901.1800"] && [aggs containsObject:@"1307605.3600"]) { scrubSettled = YES; break; }
			}
		}
		XCTAssertTrue(scrubSettled, @"near-end/reverse scrubs settle on the final page with exact values");
		NSArray<NSString *> *navFinalAggregates = [gMADBenchLastDrawnAggregateTexts copy] ?: @[];
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		result[@"navigation"] = @{
			@"sawPendingBeforeAway": @(sawPending), @"navAwayCallMs": @(navAwayMs),
			@"evalBeforeAway": @(evalBeforeAway), @"evalAfterStale": @(evalAfterStale),
			@"evalAfterFinal": @(evalAfterFinal), @"evalBeforeReturn": @(evalBeforeReturn),
			@"discardedDeliveries": @(scheduler.discardedDeliveryCount),
			@"acceptedDeliveries": @(scheduler.acceptedDeliveryCount),
			@"trajectory": trajectory,
			@"finalPageNumber": @([pageController pageNumber]),
			@"finalSliderIndex": @([(MADPageSlider *)viewer.pageSlider currentPageIndex]),
			@"finalAggregates": navFinalAggregates,
			@"totalEvaluations": @(scheduler.totalEvaluationCount),
		};
		result[@"scheduler"] = @{
			@"totalEvaluations": @(scheduler.totalEvaluationCount),
			@"completedEvaluations": @(scheduler.completedEvaluationCount),
			@"acceptedDeliveries": @(scheduler.acceptedDeliveryCount),
			@"discardedDeliveries": @(scheduler.discardedDeliveryCount),
			@"peakPendingKeys": @(scheduler.peakPendingKeyCount),
			@"cachedValues": @(scheduler.cachedValueCount),
			@"idle": @(scheduler.idle),
		};
		result[@"deliveries"] = deliveries;
	}


	if ([scenario isEqualToString:@"chrome"]) {
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		NSUInteger targetPage = pages - 1;
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		MADDocumentPageController *pageController = nil;
		MADReportPageView *pageView = nil;
		BOOL sawPending = NO;
		double deadlineMs = MADLiveUptimeMs() + 5000.0;
		while (MADLiveUptimeMs() < deadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageController = (MADDocumentPageController *)visible;
			pageView = (MADReportPageView *)pageController.documentView;
			if ([pageController pageNumber] == targetPage + 1 && pageView.hasPendingAggregate) { sawPending = YES; break; }
		}
		XCTAssertTrue(moved && sawPending, @"chrome scenario needs a pending final page");
		// Detached page view: an offscreen draw must not claim visible-page ownership.
		MADPageViewAttributes *offscreenAttributes = [[MADPageViewAttributes alloc] initWithCurrentPage:targetPage + 1
																								total:pages
																								 size:document.paperSize];
		MADDocumentPageController *offscreen = [[MADDocumentPageController alloc] initWithDocument:document
																				andPageAttributtes:offscreenAttributes];
		offscreen.delegate = pageController.delegate;
		[offscreen loadViewIfNeeded];
		offscreen.view.frame = CGRectMake(0, 0, document.paperSize.width, document.paperSize.height);
		[offscreen.view layoutIfNeeded];
		MADReportPageView *offscreenView = (MADReportPageView *)offscreen.documentView;
		BOOL offscreenWindowNil = (offscreenView.window == nil);
		UIGraphicsBeginImageContextWithOptions(offscreenView.bounds.size, NO, 1.0);
		[offscreenView drawRect:offscreenView.bounds];
		UIGraphicsEndImageContext();
		// Zoom and viewport change while the visible page is still pending.
		UIScrollView *scroller = (UIScrollView *)pageController.documentScroller;
		[scroller setZoomScale:2.0 animated:NO];
		CGPoint desiredOffset = CGPointMake(37.0, 118.0);
		[scroller setContentOffset:desiredOffset animated:NO];
		double zoomBeforeSettle = scroller.zoomScale;
		[viewer viewWillTransitionToSize:CGSizeMake(874.0, 402.0)
				 withTransitionCoordinator:[[MAD3E3B4TransitionCoordinator alloc] init]];
		[self runMainLoopFor:0.05];
		[viewer viewWillTransitionToSize:CGSizeMake(402.0, 874.0)
				 withTransitionCoordinator:[[MAD3E3B4TransitionCoordinator alloc] init]];
		NSArray<NSString *> *finalAggregates = nil;
		NSArray<NSString *> *finalTexts = nil;
		MADDocumentPageController *settled = nil;
		BOOL settledOK = [self liveSchedulerWaitForDrawnPageNumber:targetPage + 1
															 viewer:viewer
												 requiredAggregates:@[@"1307605.3600", @"83728901.1800"]
															timeout:20.0
													  aggregatesOut:&finalAggregates
														   textsOut:&finalTexts
													pageControllerOut:&settled];
		XCTAssertTrue(settledOK, @"chrome page settles with exact values after offscreen/zoom/rotation");
		XCTAssertFalse([finalTexts containsObject:@"Calculating…"]);
		XCTAssertNil(settled.documentView ? ((MADReportPageView *)settled.documentView).renderError : nil);
		UIScrollView *settledScroller = (UIScrollView *)settled.documentScroller;
		double zoomAfterSettle = settledScroller.zoomScale;
		CGPoint offsetAfterSettle = settledScroller.contentOffset;
		XCTAssertTrue(offscreenWindowNil, @"offscreen page view was detached");
		XCTAssertEqual(scheduler.discardedDeliveryCount, 0u, @"offscreen/zoom/rotation must not discard visible work");
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		result[@"chrome"] = @{
			@"offscreenWindowNil": @(offscreenWindowNil),
			@"zoomBeforeSettle": @(zoomBeforeSettle),
			@"zoomAfterSettle": @(zoomAfterSettle),
			@"offsetAfterSettle": NSStringFromCGPoint(offsetAfterSettle),
			@"finalAggregates": finalAggregates ?: @[],
			@"scheduler": @{
				@"totalEvaluations": @(scheduler.totalEvaluationCount),
				@"completedEvaluations": @(scheduler.completedEvaluationCount),
				@"acceptedDeliveries": @(scheduler.acceptedDeliveryCount),
				@"discardedDeliveries": @(scheduler.discardedDeliveryCount),
				@"idle": @(scheduler.idle),
			},
		};
	}

	if ([scenario isEqualToString:@"refresh_pending"]) {
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		NSUInteger targetPage = pages - 1;
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		BOOL sawPending = NO;
		double deadlineMs = MADLiveUptimeMs() + 5000.0;
		while (MADLiveUptimeMs() < deadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			MADDocumentPageController *page = (MADDocumentPageController *)visible;
			MADReportPageView *pageView = (MADReportPageView *)page.documentView;
			if ([page pageNumber] == targetPage + 1 && pageView.hasPendingAggregate) { sawPending = YES; break; }
		}
		XCTAssertTrue(moved && sawPending, @"refresh scenario needs a pending page");
		NSData *refreshPendingPNG = MAD3E3B4SchedulerPNG(viewer.view);
		if (refreshPendingPNG != nil) [refreshPendingPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-refresh-pending.png", tag]] atomically:YES];
		NSString *oldGeneration = [document.currentResult.identifier copy];
		NSUInteger evalBeforeRefresh = scheduler.totalEvaluationCount;
		[viewer refresh:nil];
		BOOL refreshIdle = [self liveWaitForReloadIdleViewer:viewer timeout:240.0];
		XCTAssertTrue(refreshIdle, @"production viewer refresh completed");
		[self runMainLoopFor:0.05];
		NSString *newGeneration = [document.currentResult.identifier copy];
		XCTAssertNotEqualObjects(newGeneration, oldGeneration, @"refresh published a new generation");
		XCTAssertTrue(document.resultVerified, @"refreshed result is verified");
		NSUInteger refreshedPages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertGreaterThan(refreshedPages, (NSUInteger)1000);
		NSDate *discardDeadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (discardDeadline.timeIntervalSinceNow > 0 && scheduler.discardedDeliveryCount == 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
		}
		NSUInteger refreshedTarget = refreshedPages - 1;
		[viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(refreshedTarget + 1)]];
		NSArray<NSString *> *finalAggregates = nil;
		NSArray<NSString *> *finalTexts = nil;
		MADDocumentPageController *settled = nil;
		BOOL settledOK = [self liveSchedulerWaitForDrawnPageNumber:refreshedTarget + 1
															 viewer:viewer
												 requiredAggregates:@[@"1307605.3600", @"83728901.1800"]
															timeout:30.0
													  aggregatesOut:&finalAggregates
														   textsOut:&finalTexts
													pageControllerOut:&settled];
		XCTAssertTrue(settledOK, @"refreshed final page settles with exact values");
		XCTAssertFalse([finalTexts containsObject:@"Calculating…"]);
		XCTAssertNotNil(settled, @"refreshed page controller exists");
		XCTAssertNil(((MADReportPageView *)settled.documentView).renderError);
		XCTAssertGreaterThanOrEqual(scheduler.discardedDeliveryCount, (NSUInteger)1, @"stale pre-refresh delivery rejected");
		NSData *refreshRecoveredPNG = MAD3E3B4SchedulerPNG(viewer.view);
		if (refreshRecoveredPNG != nil) [refreshRecoveredPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-refresh-recovered.png", tag]] atomically:YES];
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		result[@"refresh"] = @{
			@"oldGeneration": oldGeneration ?: @"",
			@"newGeneration": newGeneration ?: @"",
			@"generationsDiffer": @(![oldGeneration isEqualToString:newGeneration]),
			@"evalBeforeRefresh": @(evalBeforeRefresh),
			@"refreshedPages": @(refreshedPages),
			@"finalAggregates": finalAggregates ?: @[],
			@"scheduler": @{
				@"totalEvaluations": @(scheduler.totalEvaluationCount),
				@"completedEvaluations": @(scheduler.completedEvaluationCount),
				@"acceptedDeliveries": @(scheduler.acceptedDeliveryCount),
				@"discardedDeliveries": @(scheduler.discardedDeliveryCount),
				@"idle": @(scheduler.idle),
			},
		};
	}

	if ([scenario isEqualToString:@"replace"]) {
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		NSUInteger targetPage = pages - 1;
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		BOOL sawPending = NO;
		double deadlineMs = MADLiveUptimeMs() + 5000.0;
		while (MADLiveUptimeMs() < deadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			MADDocumentPageController *page = (MADDocumentPageController *)visible;
			MADReportPageView *pageView = (MADReportPageView *)page.documentView;
			if ([page pageNumber] == targetPage + 1 && pageView.hasPendingAggregate) { sawPending = YES; break; }
		}
		XCTAssertTrue(moved && sawPending, @"replacement scenario needs a pending old-document page");
		NSData *replaceOldPendingPNG = MAD3E3B4SchedulerPNG(viewer.view);
		if (replaceOldPendingPNG != nil) [replaceOldPendingPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-replace-old-pending.png", tag]] atomically:YES];
		MADVisiblePageAggregateScheduler *oldScheduler = scheduler;
		NSString *otherSample = @"agg_group";
		NSURL *otherSource = [directory URLByAppendingPathComponent:[otherSample stringByAppendingString:@".mad"]];
		XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:otherSource.path], @"agg_group fixture is staged");
		NSURL *otherURL = [directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-%@-%@.mad", otherSample, tag, token]];
		NSError *copyOtherError = nil;
		XCTAssertTrue([[NSFileManager defaultManager] copyItemAtURL:otherSource toURL:otherURL error:&copyOtherError], @"%@", copyOtherError);
		MADocument *otherDocument = [[MADocument alloc] initWithFileURL:otherURL];
		XCTAssertTrue([self liveOpenDocument:otherDocument], @"other document opened");
		MADViewerController *otherViewer = nil;
		MADVisiblePageAggregateScheduler *otherScheduler = nil;
		NSArray<NSError *> *otherErrors = nil;
		[viewer setDocument:otherDocument];
		XCTAssertNil(document.visiblePageAggregateScheduler, @"old document detached its scheduler");
		[viewer viewDidAppear:NO];
		BOOL reloadIdle = [self liveWaitForReloadIdleViewer:viewer timeout:180.0];
		XCTAssertTrue(reloadIdle, @"replacement reload completed");
		[self runMainLoopFor:0.05];
		NSUInteger otherPages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		// The reload helper above used the document's existing publication; if the
		// new document had no publication yet, refresh it now through the viewer.
		if (otherDocument.currentResult == nil) {
			MADOperationRefreshReload *refresh = [self liveSchedulerRefreshDocument:otherDocument viewer:viewer timeout:240.0 errorsOut:&otherErrors];
			XCTAssertTrue(refresh.isFinished && refresh.completedSuccessfully, @"other document refresh: %@", otherErrors);
			[self liveWaitForPages:viewer timeout:180.0];
			otherPages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		}
		XCTAssertGreaterThan(otherPages, (NSUInteger)1000);
		otherScheduler = viewer.visiblePageAggregateScheduler;
		XCTAssertNotNil(otherScheduler, @"replacement scheduler exists");
		XCTAssertNotEqual(otherScheduler, oldScheduler, @"replacement uses a new scheduler");
		NSUInteger otherTarget = otherPages - 1;
		BOOL movedOther = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(otherTarget + 1)]];
		XCTAssertTrue(movedOther);
		NSArray<NSString *> *finalAggregates = nil;
		NSArray<NSString *> *finalTexts = nil;
		MADDocumentPageController *settled = nil;
		BOOL settledOK = [self liveSchedulerWaitForDrawnPageNumber:otherTarget + 1
															 viewer:viewer
												 requiredAggregates:nil
															timeout:30.0
													  aggregatesOut:&finalAggregates
														   textsOut:&finalTexts
													pageControllerOut:&settled];
		XCTAssertTrue(settledOK, @"replacement document final page settles");
		XCTAssertFalse([finalTexts containsObject:@"Calculating…"]);
		XCTAssertTrue([finalAggregates containsObject:@"1307605.3600"],
					  @"replacement document group aggregate: %@", finalAggregates);
		XCTAssertFalse([finalAggregates containsObject:@"83728901.1800"],
					   @"old document report aggregate must not leak into the replacement");
		XCTAssertNil(((MADReportPageView *)settled.documentView).renderError);
		NSData *replaceSettledPNG = MAD3E3B4SchedulerPNG(viewer.view);
		if (replaceSettledPNG != nil) [replaceSettledPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-replace-new-settled.png", tag]] atomically:YES];
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		result[@"replacement"] = @{
			@"oldSchedulerEvaluations": @(oldScheduler.totalEvaluationCount),
			@"oldSchedulerDiscarded": @(oldScheduler.discardedDeliveryCount),
			@"newSchedulerEvaluations": @(otherScheduler.totalEvaluationCount),
			@"newSchedulerAccepted": @(otherScheduler.acceptedDeliveryCount),
			@"finalAggregates": finalAggregates ?: @[],
			@"otherPages": @(otherPages),
		};
		[viewer setDocument:document];
		[self liveCloseDocument:otherDocument];
		[[NSFileManager defaultManager] removeItemAtURL:otherURL error:NULL];
	}

	if ([scenario isEqualToString:@"dismiss"]) {
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		NSUInteger targetPage = pages - 1;
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		BOOL sawPending = NO;
		double deadlineMs = MADLiveUptimeMs() + 5000.0;
		while (MADLiveUptimeMs() < deadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			MADDocumentPageController *page = (MADDocumentPageController *)visible;
			MADReportPageView *pageView = (MADReportPageView *)page.documentView;
			if ([page pageNumber] == targetPage + 1 && pageView.hasPendingAggregate) { sawPending = YES; break; }
		}
		XCTAssertTrue(moved && sawPending, @"dismiss scenario needs a pending page");
		NSData *dismissPendingPNG = MAD3E3B4SchedulerPNG(viewer.view);
		if (dismissPendingPNG != nil) [dismissPendingPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-dismiss-pending.png", tag]] atomically:YES];
		NSUInteger acceptedBeforeDismiss = scheduler.acceptedDeliveryCount;
		[viewer willMoveToParentViewController:nil];
		[viewer viewDidDisappear:NO];
		NSDate *dismissDeadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (dismissDeadline.timeIntervalSinceNow > 0 && scheduler.discardedDeliveryCount == 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
		}
		XCTAssertGreaterThanOrEqual(scheduler.discardedDeliveryCount, (NSUInteger)1, @"dismissed viewer rejected its in-flight value");
		XCTAssertEqual(scheduler.acceptedDeliveryCount, acceptedBeforeDismiss, @"dismissed viewer accepted no further value");
		XCTAssertTrue(scheduler.idle, @"dismissed scheduler has no active or pending work");
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		result[@"dismissal"] = @{
			@"acceptedBeforeDismiss": @(acceptedBeforeDismiss),
			@"acceptedAfterDismiss": @(scheduler.acceptedDeliveryCount),
			@"discarded": @(scheduler.discardedDeliveryCount),
			@"idle": @(scheduler.idle),
		};
	}

	if ([scenario isEqualToString:@"error_retry"]) {
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		NSURL *backupURL = [directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-held-%@.mad", sample, tag]];
		NSError *moveError = nil;
		BOOL movedAside = [[NSFileManager defaultManager] moveItemAtURL:madURL toURL:backupURL error:&moveError];
		XCTAssertTrue(movedAside, @"hold the saved document: %@", moveError);
		NSUInteger targetPage = pages - 1;
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		XCTAssertTrue(moved);
		NSDate *errorDeadline = [NSDate dateWithTimeIntervalSinceNow:15.0];
		MADDocumentPageController *pageController = nil;
		MADReportPageView *pageView = nil;
		BOOL errorShown = NO;
		while (errorDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			pageController = (MADDocumentPageController *)visible;
			pageView = (MADReportPageView *)pageController.documentView;
			if ([pageController pageNumber] != targetPage + 1) continue;
			if (pageView.renderError != nil && !pageView.hasPendingAggregate && scheduler.idle) { errorShown = YES; break; }
		}
		XCTAssertTrue(errorShown, @"failed offline aggregate shows failure feedback instead of staying pending");
		NSData *errorPNG = MAD3E3B4SchedulerPNG(viewer.view);
		if (errorPNG != nil) [errorPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-error.png", tag]] atomically:YES];
		NSString *accessibilityOnError = [pageController accessibilityPageContent];
		NSString *alertText = viewer.presentedViewController != nil ? viewer.presentedViewController.title ?: @"" : @"";
		BOOL statusError = viewer.labelStatus.isDisplayingErrorStatus;
		if (viewer.presentedViewController != nil) {
			[viewer dismissViewControllerAnimated:NO completion:nil];
			[self runMainLoopFor:0.05];
		}
		NSError *restoreError = nil;
		BOOL restored = [[NSFileManager defaultManager] moveItemAtURL:backupURL toURL:madURL error:&restoreError];
		XCTAssertTrue(restored, @"restore document: %@", restoreError);
		[viewer refresh:nil];
		BOOL refreshIdle = [self liveWaitForReloadIdleViewer:viewer timeout:240.0];
		XCTAssertTrue(refreshIdle, @"retry refresh completed");
		[self runMainLoopFor:0.05];
		NSUInteger retryPages = [[viewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertGreaterThan(retryPages, (NSUInteger)1000);
		[viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)retryPages]];
		NSArray<NSString *> *finalAggregates = nil;
		NSArray<NSString *> *finalTexts = nil;
		MADDocumentPageController *settled = nil;
		BOOL settledOK = [self liveSchedulerWaitForDrawnPageNumber:retryPages
															 viewer:viewer
												 requiredAggregates:@[@"1307605.3600", @"83728901.1800"]
															timeout:30.0
													  aggregatesOut:&finalAggregates
														   textsOut:&finalTexts
													pageControllerOut:&settled];
		XCTAssertTrue(settledOK, @"retry settled after restoring the saved document");
		XCTAssertFalse([finalTexts containsObject:@"Calculating…"]);
		XCTAssertNil(((MADReportPageView *)settled.documentView).renderError);
		NSData *recoveredPNG = MAD3E3B4SchedulerPNG(viewer.view);
		if (recoveredPNG != nil) [recoveredPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-recovered.png", tag]] atomically:YES];
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		result[@"errorRetry"] = @{
			@"errorShown": @(errorShown),
			@"accessibilityOnError": accessibilityOnError ?: @"",
			@"alertTitle": alertText,
			@"statusError": @(statusError),
			@"retryPages": @(retryPages),
			@"finalAggregates": finalAggregates ?: @[],
			@"scheduler": @{
				@"totalEvaluations": @(scheduler.totalEvaluationCount),
				@"acceptedDeliveries": @(scheduler.acceptedDeliveryCount),
				@"discardedDeliveries": @(scheduler.discardedDeliveryCount),
				@"idle": @(scheduler.idle),
			},
		};
	}

	if ([scenario isEqualToString:@"two_docs"]) {
		NSString *otherToken = [[NSUUID UUID].UUIDString substringToIndex:8].lowercaseString;
		NSURL *otherURL = [directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-%@-%@.mad", sample, tag, otherToken]];
		NSError *copyOtherError = nil;
		XCTAssertTrue([[NSFileManager defaultManager] copyItemAtURL:sourceDocumentURL toURL:otherURL error:&copyOtherError], @"%@", copyOtherError);
		MADocument *otherDocument = [[MADocument alloc] initWithFileURL:otherURL];
		XCTAssertTrue([self liveOpenDocument:otherDocument], @"second document opened");
		MADViewerController *otherViewer = [self liveSchedulerViewerForDocument:otherDocument];
		MADVisiblePageAggregateScheduler *otherScheduler = otherViewer.visiblePageAggregateScheduler;
		XCTAssertNotNil(otherScheduler);
		XCTAssertNotEqual(otherScheduler, scheduler);
		NSMutableArray<NSDictionary *> *otherDeliveries = [NSMutableArray array];
		MADVisiblePageAggregateDeliveryBlock otherViewerDelivery = otherScheduler.deliveryHandler;
		otherScheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
			[otherDeliveries addObject:@{ @"page": @(pageIndex), @"value": value != nil ? [value description] : @"",
										  @"accepted": @(accepted), @"error": error != nil ? error.localizedDescription : @"" }];
			if (otherViewerDelivery != nil) otherViewerDelivery(pageIndex, key, value, error, accepted);
		};
		NSArray<NSError *> *otherErrors = nil;
		MADOperationRefreshReload *otherRefresh = [self liveSchedulerRefreshDocument:otherDocument
																			  viewer:otherViewer
																			 timeout:240.0
																		  errorsOut:&otherErrors];
		XCTAssertTrue(otherRefresh.isFinished && otherRefresh.completedSuccessfully, @"second document refreshed: %@", otherErrors);
		[self liveWaitForPages:otherViewer timeout:180.0];
		NSUInteger otherPages = [[otherViewer.pageSlider valueForKey:@"numberOfPages"] unsignedIntegerValue];
		XCTAssertGreaterThan(otherPages, (NSUInteger)1000);
		NSUInteger pageA = pages;
		NSUInteger pageB = otherPages;
		BOOL movedA = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)pageA]];
		BOOL movedB = [otherViewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)pageB]];
		XCTAssertTrue(movedA && movedB);
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		BOOL settledA = NO, settledB = NO;
		while (deadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visA = [viewer visiblePageViewController];
			id visB = [otherViewer visiblePageViewController];
			if (![visA isKindOfClass:[MADDocumentPageController class]] ||
				![visB isKindOfClass:[MADDocumentPageController class]]) continue;
			MADReportPageView *viewA = (MADReportPageView *)((MADDocumentPageController *)visA).documentView;
			MADReportPageView *viewB = (MADReportPageView *)((MADDocumentPageController *)visB).documentView;
			if (((MADDocumentPageController *)visA).pageNumber == pageA && !viewA.hasPendingAggregate && scheduler.idle) settledA = YES;
			if (((MADDocumentPageController *)visB).pageNumber == pageB && !viewB.hasPendingAggregate && otherScheduler.idle) settledB = YES;
			if (settledA && settledB) break;
		}
		XCTAssertTrue(settledA && settledB, @"both viewers settled independently");
		NSMutableArray<NSString *> *valuesA = [NSMutableArray array];
		for (NSDictionary *d in deliveries) if ([d[@"accepted"] boolValue]) [valuesA addObject:d[@"value"]];
		NSMutableArray<NSString *> *valuesB = [NSMutableArray array];
		for (NSDictionary *d in otherDeliveries) if ([d[@"accepted"] boolValue]) [valuesB addObject:d[@"value"]];
		XCTAssertTrue([valuesA containsObject:@"1307605.36"] && [valuesA containsObject:@"83728901.18"], @"doc A values: %@", valuesA);
		XCTAssertTrue([valuesB containsObject:@"1307605.36"] && [valuesB containsObject:@"83728901.18"], @"doc B values: %@", valuesB);
		XCTAssertGreaterThan(scheduler.totalEvaluationCount, (NSUInteger)0);
		XCTAssertGreaterThan(otherScheduler.totalEvaluationCount, (NSUInteger)0);
		result[@"twoDocs"] = @{
			@"pagesA": @(pageA), @"pagesB": @(pageB),
			@"schedulerA": @{ @"evaluations": @(scheduler.totalEvaluationCount),
							  @"accepted": @(scheduler.acceptedDeliveryCount),
							  @"discarded": @(scheduler.discardedDeliveryCount),
							  @"workerQueue": scheduler.lastWorkerQueueLabel ?: @"" },
			@"schedulerB": @{ @"evaluations": @(otherScheduler.totalEvaluationCount),
							  @"accepted": @(otherScheduler.acceptedDeliveryCount),
							  @"discarded": @(otherScheduler.discardedDeliveryCount),
							  @"workerQueue": otherScheduler.lastWorkerQueueLabel ?: @"" },
			@"valuesA": valuesA, @"valuesB": valuesB,
		};
		[otherViewer.view.window setHidden:YES];
		[self liveCloseDocument:otherDocument];
		[[NSFileManager defaultManager] removeItemAtURL:otherURL error:NULL];
	}


	if ([scenario isEqualToString:@"measure"]) {
		Method captureOriginal = NULL, captureReplacement = NULL;
		BOOL captureInstalled = MAD3E3B4BeginDrawCapture(&captureOriginal, &captureReplacement);
		NSUInteger targetPage = pages - 1;
		NSMutableArray<NSNumber *> *heartbeats = [NSMutableArray array];
		NSTimer *heartbeat = [NSTimer timerWithTimeInterval:0.01 repeats:YES block:^(NSTimer * __unused timer) {
			[heartbeats addObject:@(MADLiveUptimeMs())];
		}];
		[[NSRunLoop mainRunLoop] addTimer:heartbeat forMode:NSRunLoopCommonModes];
		double cpuStart = MADLiveProcessCPUSeconds();
		double threadStart = MADLiveThreadCPUSeconds();
		double footprintBefore = MADLivePhysFootprintMB();
		double navStart = MADLiveUptimeMs();
		BOOL moved = [viewer goToPageNumberText:[NSString stringWithFormat:@"%lu", (unsigned long)(targetPage + 1)]];
		double navCallMs = MADLiveUptimeMs() - navStart;
		BOOL sawPending = NO;
		double firstPendingMs = -1;
		double navDeadlineMs = MADLiveUptimeMs() + 5000.0;
		while (MADLiveUptimeMs() < navDeadlineMs) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
			id visible = [viewer visiblePageViewController];
			if (![visible isKindOfClass:[MADDocumentPageController class]]) continue;
			MADDocumentPageController *page = (MADDocumentPageController *)visible;
			MADReportPageView *pageView = (MADReportPageView *)page.documentView;
			if ([page pageNumber] == targetPage + 1 && pageView.hasPendingAggregate) {
				sawPending = YES;
				firstPendingMs = MADLiveUptimeMs() - navStart;
				break;
			}
		}
		NSArray<NSString *> *finalAggregates = nil;
		NSArray<NSString *> *finalTexts = nil;
		MADDocumentPageController *settled = nil;
		BOOL settledOK = [self liveSchedulerWaitForDrawnPageNumber:targetPage + 1
															 viewer:viewer
												 requiredAggregates:nil
															timeout:30.0
													  aggregatesOut:&finalAggregates
														   textsOut:&finalTexts
													pageControllerOut:&settled];
		double settleLoopMs = MADLiveUptimeMs() - navStart;
		double lastDrawRelativeMs = gMADBenchDrawnTimesMs.lastObject != nil
			? gMADBenchDrawnTimesMs.lastObject.doubleValue - navStart : -1;
		[heartbeat invalidate];
		double cpuEnd = MADLiveProcessCPUSeconds();
		double threadEnd = MADLiveThreadCPUSeconds();
		double footprintAfter = MADLivePhysFootprintMB();
		NSMutableArray<NSNumber *> *gaps = [NSMutableArray array];
		for (NSUInteger i = 1; i < heartbeats.count; i++) {
			[gaps addObject:@(heartbeats[i].doubleValue - heartbeats[i - 1].doubleValue)];
		}
		NSDictionary *gapStats = MADBenchLatencyStatsDetailed(gaps);
		NSMutableArray<NSNumber *> *deliveryRelativeTimes = [NSMutableArray array];
		NSMutableArray<NSString *> *deliveryValues = [NSMutableArray array];
		NSMutableArray<NSNumber *> *deliveryPages = [NSMutableArray array];
		for (NSDictionary *delivery in deliveries) {
			if (![delivery[@"accepted"] boolValue]) continue;
			[deliveryRelativeTimes addObject:@([delivery[@"t"] doubleValue] - navStart)];
			[deliveryValues addObject:delivery[@"value"] ?: @""];
			[deliveryPages addObject:delivery[@"page"] ?: @0];
		}
		NSUInteger finalPageDraws = 0;
		for (NSNumber *drawn in gMADBenchDrawnPageNumbers ?: @[]) {
			if (drawn.unsignedIntegerValue == targetPage + 1) finalPageDraws++;
		}
		NSData *settledPNG = MAD3E3B4SchedulerPNG(viewer.view);
		MAD3E3B4EndDrawCapture(captureInstalled, captureOriginal, captureReplacement);
		XCTAssertTrue(moved && sawPending && settledOK, @"measure scenario completed pending and settlement");
		XCTAssertFalse([finalTexts containsObject:@"Calculating…"]);
		result[@"measure"] = @{
			@"targetPage": @(targetPage + 1),
			@"navCallMs": @(navCallMs),
			@"sawPending": @(sawPending),
			@"firstPendingLoopMs": @(firstPendingMs),
			@"settleLoopMs": @(settleLoopMs),
			@"lastDrawRelativeMs": @(lastDrawRelativeMs),
			@"finalPageDraws": @(finalPageDraws),
			@"finalAggregates": finalAggregates ?: @[],
			@"deliveryRelativeTimesMs": deliveryRelativeTimes,
			@"deliveryValues": deliveryValues,
			@"deliveryPages": deliveryPages,
			@"heartbeats": @{
				@"count": @(heartbeats.count),
				@"maxGapMs": gapStats[@"worstMs"] ?: @0,
				@"p95GapMs": gapStats[@"p95Ms"] ?: @0,
				@"p50GapMs": gapStats[@"p50Ms"] ?: @0,
			},
			@"cpuSeconds": @{ @"process": @(cpuEnd > 0 && cpuStart > 0 ? cpuEnd - cpuStart : -1),
							  @"mainThread": @(threadEnd > 0 && threadStart > 0 ? threadEnd - threadStart : -1) },
			@"footprintMB": @{ @"before": @(footprintBefore), @"after": @(footprintAfter) },
			@"scheduler": @{
				@"totalEvaluations": @(scheduler.totalEvaluationCount),
				@"completedEvaluations": @(scheduler.completedEvaluationCount),
				@"acceptedDeliveries": @(scheduler.acceptedDeliveryCount),
				@"discardedDeliveries": @(scheduler.discardedDeliveryCount),
				@"peakPendingKeys": @(scheduler.peakPendingKeyCount),
				@"cachedValues": @(scheduler.cachedValueCount),
				@"lastWorkerMainThread": @(scheduler.lastEvaluationRanOnMainThread),
				@"workerQueueLabel": scheduler.lastWorkerQueueLabel ?: @"",
				@"idle": @(scheduler.idle),
			},
		};
		if (settledPNG != nil) [settledPNG writeToURL:[directory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"ux3b4-%@-measure-settled.png", tag]] atomically:YES];
	}

	// Common cleanup/output for scenarios handled above and below.
	NSURL *out = [directory URLByAppendingPathComponent:[NSString stringWithFormat:@"ux3b4-accept-%@.plist", tag]];
	XCTAssertTrue([result writeToFile:out.path atomically:YES]);
	NSLog(@"UX3B4 ACCEPT %@ %@ result=%@", scenario, tag, out.path);
	[viewer.view.window setHidden:YES];
	[self liveCloseDocument:document];
	[[NSFileManager defaultManager] removeItemAtURL:madURL error:NULL];
}

@end
