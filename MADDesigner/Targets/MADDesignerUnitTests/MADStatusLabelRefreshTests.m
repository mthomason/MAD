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
#import <MADFoundation/MADOperationQueue.h>
#import <MAD/MADocument.h>
#import <MAD/MADNotificationDidFormatPage.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADPrintPageRenderer.h>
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

@interface MADViewerController : UIPageViewController
@property (nonatomic, weak) MADLabelStatus *labelStatus;
- (instancetype)initWithCoder:(NSCoder *)aDecoder;
+ (instancetype)newViewerController:(MADocument *)document;
- (void)setDocument:(MADocument *)document;
- (void)operationDidFinish:(MADOperation *)operation errors:(NSArray<NSError *> *)errors;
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
- (void)reportPrintFailureWithError:(nullable NSError *)error renderer:(nullable MADPrintPageRenderer *)renderer;
@end

@interface MADReportPageView : UIView
@property (nonatomic, weak) id delegatePage;
@property (nonatomic, assign) BOOL drawBlankPage;
@property (nonatomic, strong, readonly, nullable) NSError *renderError;
@end

@interface MADPageViewAttributes : NSObject
- (instancetype)initWithCurrentPage:(NSUInteger)currentPageNumber
							  total:(NSUInteger)numberOfPages
							   size:(CGSize)size;
@end

@interface MADDocumentPageController : UIViewController
@property (nonatomic, weak) id delegate;
@property (readonly, nonatomic, weak) UIView *documentView;
+ (instancetype)newDocumentPageController:(MADocument *)document
						   pageAttributes:(MADPageViewAttributes *)pageAttributes;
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

// The viewer's side of the protocol, which is the only object the reload operation talks
// to.  The two calls that matter are copied from MADViewerController:
// -operation:didFormatPage: hands each posted page number to the label, and
// -operation:updatePages: hands it the final page position, which is what replaces the
// formatting line when the format finishes.
@interface MADRecordingStatusViewController : NSObject <MADRefreshReloadObserverProtocol>
@property (nonatomic, strong) MADRecordingLabelStatus *label;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *formattedPages;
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

@interface MADStatusLabelRefreshTests : XCTestCase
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

@end
