//
//  MUIViewControllerReportViewer.m
//  Reports
//
//  Created by Michael Thomason on 3/1/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADViewerController_Private.h"
#import "MADViewerController+PrintingAndExport.h"
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADPrintPageRendererDataSource.h>

static NSString * const MADImageBarButtonItemMadViewer8 = @"UIBarButtonItemMadViewer8";
static NSString * const MADStoryboardIDViewerController = @"MADIdentifierStoryboardViewerViewController";
static const CGFloat MADBarButtonItemsMargin = 8.0;

static NSLocale *MADViewerEffectiveLocale(NSLocale * _Nullable locale) {
	return locale ?: [NSLocale currentLocale];
}

static NSString *MADViewerErrorSignature(NSError * _Nullable error) {
	if (error == nil) return @"";
	return [NSString stringWithFormat:@"%@|%ld|%@|%@", error.domain, (long)error.code,
			error.localizedDescription ?: @"", error.localizedFailureReason ?: @""];
}

@implementation UIResponder (MADViewerController)

- (void)done:(id __unused)eh { [[self nextResponder] done:nil]; }

@end

@implementation MADViewerController

@dynamic tabBarController;
@synthesize document = _document, title = _title;

- (void)didReceiveMemoryWarning {
	[super didReceiveMemoryWarning];
	// Release decoded derived-layout pages; they are disposable and re-read
	// from the verified publication's layout store on demand.
	MADocument *document = self.document;
	if (document != nil) {
		[document.reportFormatter purgeDecodedLayoutCaches];
	}
}

+ (BOOL)isRefreshCancellationError:(nullable NSError *)error {
	return error != nil &&
		[error.domain isEqualToString:MADOperationRefreshErrorDomain] &&
		error.code == MADOperationRefreshErrorCancelled;
}

+ (NSString *)errorDetailForError:(nullable NSError *)error fallback:(nullable NSString *)fallback {
	if (error == nil) return fallback ?: @"";
	NSString *desc = error.localizedDescription;
	if (desc.length == 0) desc = fallback ?: @"";
	NSString *reason = error.localizedFailureReason;
	if (reason.length > 0 && ![reason isEqualToString:desc] && ![desc containsString:reason]) {
		return [NSString stringWithFormat:@"%@ — %@", desc, reason];
	}
	return desc;
}

+ (NSString *)formattedRefreshDate:(nullable NSDate *)date locale:(nullable NSLocale *)locale {
	if (date == nil) return @"";
	NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
	formatter.locale = MADViewerEffectiveLocale(locale);
	formatter.dateStyle = NSDateFormatterMediumStyle;
	formatter.timeStyle = NSDateFormatterShortStyle;
	return [formatter stringFromDate:(NSDate * _Nonnull)date] ?: @"";
}

+ (NSString *)refreshFailureStatusForPreviousResult:(BOOL)hasPreviousResult
								previousRefreshDate:(nullable NSDate *)previousRefreshDate
											locale:(nullable NSLocale *)locale {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	if (!hasPreviousResult) {
		return NSLocalizedString(@"Refresh failed.", @"Viewer status line: the refresh failed with no more specific reason.");
	}
	if (previousRefreshDate != nil) {
		NSString *format = NSLocalizedString(@"Showing previous result — refresh failed · Refreshed %1$@",
			@"Viewer status line when a refresh fails and the previous result is still shown. %1$@ is the verified refresh date and time of the previous result; the specific error is shown as the status detail and in the refresh alert.");
		NSString *date = [self formattedRefreshDate:previousRefreshDate locale:effective];
		return [[NSString alloc] initWithFormat:format locale:effective, date];
	}
	return NSLocalizedString(@"Showing previous result — refresh failed · Refresh time unavailable",
		@"Viewer status line when a refresh fails and the previous result is still shown but its refresh time is unknown; the specific error is shown as the status detail and in the refresh alert.");
}

+ (NSString *)refreshCancellationStatusForPreviousResult:(BOOL)hasPreviousResult
									 previousRefreshDate:(nullable NSDate *)previousRefreshDate
												 locale:(nullable NSLocale *)locale {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	if (!hasPreviousResult) {
		return NSLocalizedString(@"Refresh cancelled.", @"Viewer status line when a refresh is cancelled and no previous result is available.");
	}
	if (previousRefreshDate != nil) {
		NSString *format = NSLocalizedString(@"Showing previous result — refresh cancelled · Refreshed %1$@",
			@"Viewer status line when a refresh is cancelled and the previous result is still shown. %1$@ is the verified refresh date and time of the previous result.");
		NSString *date = [self formattedRefreshDate:previousRefreshDate locale:effective];
		return [[NSString alloc] initWithFormat:format locale:effective, date];
	}
	return NSLocalizedString(@"Showing previous result — refresh cancelled · Refresh time unavailable",
		@"Viewer status line when a refresh is cancelled and the previous result is still shown but its refresh time is unknown.");
}

+ (NSString *)renderFailureStatusMessage {
	return NSLocalizedString(@"Could not render the report.", @"Viewer status line and page message when the report could not be rendered.");
}

+ (NSString *)staleQueryPreviewMessage {
	return NSLocalizedString(@"Design preview — Refresh the report to verify results.",
		@"Viewer status when a prior result is shown as a labelled design preview after a query change that preserves row semantics; it is not a verified result.");
}

+ (NSString *)staleQueryRequiresRefreshMessage {
	return NSLocalizedString(@"The query changed. Refresh the report to run it and view verified results.",
		@"Viewer status when a query change altered row semantics, so the prior result cannot be previewed and a refresh is required.");
}

+ (NSString *)refreshRequiredMessageForLoadState:(MADDocumentPublicationLoadState)state {
	if (state == MADDocumentPublicationLoadStateLegacy) {
		return NSLocalizedString(@"The cached result uses an older format that this version cannot open. Refresh the report to rebuild it.",
			@"Viewer first-use status when an obsolete cache format is present.");
	}
	if (state == MADDocumentPublicationLoadStateInvalid) {
		return NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
			@"Viewer first-use status when a saved result fails verification.");
	}
	return NSLocalizedString(@"Refresh the report to run its query and render the result you will review and export.",
		@"Viewer first-use status when the report has no saved result.");
}

+ (void)setNavigationBarAppearanceTinted {
	NSArray <Class <UIAppearanceContainer>> *classes;
	Class thisClass = self;
	classes = [[NSArray alloc] initWithObjects: thisClass, nil];
	UINavigationBar *appearanceProxy;
	appearanceProxy = [UINavigationBar appearanceWhenContainedInInstancesOfClasses:classes];
	appearanceProxy.barTintColor = nil;
	appearanceProxy.tintColor = [UIColor systemBlueColor];
}

+ (void)setNavigationBarAppearanceHighlighted {
	NSArray <Class <UIAppearanceContainer>> *classes = [[NSArray alloc] initWithObjects: self, nil];
	UINavigationBar *appearanceProxy = [UINavigationBar appearanceWhenContainedInInstancesOfClasses:classes];
	appearanceProxy.barTintColor = nil;
	appearanceProxy.tintColor = [MADColorEverydayApps newColorRed];
}

+ (instancetype)newViewerController:(MADocument *)document {
	id controller = [[UIStoryboard storyboardWithName: @"MADDesigner" bundle: [NSBundle mainBundle]] instantiateViewControllerWithIdentifier: MADStoryboardIDViewerController];
	[((typeof(self))controller) setDocument: document];
	return controller;
}

#pragma mark -
#pragma mark Dealloc

- (void)dealloc {
	[self cancelActiveRefresh];
	[self detachVisiblePageAggregateScheduler];
	if (_timerLabelTimeSinceRefreh != nil) {
		if ([_timerLabelTimeSinceRefreh respondsToSelector:@selector(isValid)]) {
			if (_timerLabelTimeSinceRefreh.valid) {
				[_timerLabelTimeSinceRefreh invalidate];
			}
		}
		_timerLabelTimeSinceRefreh = nil;
	}
}

- (void)timerDealloc {
	NSTimer *timer = self.timerLabelTimeSinceRefreh;
	if (timer != nil) {
		if ([timer respondsToSelector:@selector(isValid)]) {
			if (timer.valid) {
				[timer invalidate];
			}
		}
		timer = nil;
		self.timerLabelTimeSinceRefreh = nil;
	}
}

#pragma mark -
#pragma mark Initialize

- (instancetype)initWithCoder:(NSCoder *)aDecoder {
	if (self = [super initWithCoder:aDecoder]) {
		_isFirstAppearance = YES;
		_firstTimeViewWillLayoutSubviews = YES;
		_activityExporting = NO;
		_didRefreshBeforeReaload = NO;
		_refreshing = NO;
		_startedRefresh = NO;
		_pageIsAnimating = NO;
		_updatingOfTimerIsPaused = NO;
		_lastCacheDate = nil;
		_selectedPaperType = MTPaperTypeLetter;
		_renderedPaperType = MTPaperTypeLetter;
		
		MADOperationQueue *refreshQueue = [[MADOperationQueue alloc] init];
		self.refreshQueue = refreshQueue;
		
		MADPageSlider *pageSlider = [[MADPageSlider alloc] init];
		self.pageSlider = pageSlider;
	}
	return self;
}

#pragma mark -
#pragma mark UIViewController Standard Callbacks

- (void)viewDidLoad {
	[super viewDidLoad];
	
	self.accessibilityTraits = self.accessibilityTraits | UIAccessibilityTraitCausesPageTurn;
	
	self.view.backgroundColor = [UIColor secondarySystemBackgroundColor];
	[MADThemeManager applyAppearanceToBarButtonItem:_barButtonItemRefresh traitCollection:self.traitCollection];
	self.edgesForExtendedLayout = UIRectEdgeNone;
	
	_currentLocation = MADReportPositionMake(0, 0);
	if (_selectedPaperType == 0) _selectedPaperType = MTPaperTypeLetter;
	if (_renderedPaperType == 0) _renderedPaperType = MTPaperTypeLetter;
	[self rebuildPaperSizeBarButtonItem];
	
	_refreshing = NO;
	_startedRefresh = NO;
}

- (void)viewWillAppear:(BOOL)animated {
	[super viewWillAppear:animated];
	
	self.dataSource = self;
	self.delegate = self;
	
	MADPageSlider *pageSlider = self.pageSlider;
	pageSlider.sliderDelegate = self;
	[self.view addSubview: pageSlider];
	[self.view bringSubviewToFront: pageSlider];

	[self.navigationController.toolbar setNeedsLayout];
}

- (void)viewWillDisappear:(BOOL)animated {
	[super viewWillDisappear:animated];
	self.pageSlider.sliderDelegate = nil;
	[self.pageSlider removeFromSuperview];
}

- (void)viewDidAppear:(BOOL)animated {
	[super viewDidAppear:animated];

	[self updateNavigationPrompt:animated];

	MADocument *document = self.document;
	[document setPaperType:self.renderedPaperType];
	
	MADRefreshOperationReload *reload = [[MADRefreshOperationReload alloc] initWithDocument: document
																			 viewController: self];
	
	MADPageViewAttributes *pageAttributes = [[MADPageViewAttributes alloc] initWithPosition: _currentLocation
																					   size: document.paper.paperSize];
	MADDocumentPageController *page = [MADDocumentPageController newDocumentPageController: document
																			pageAttributes: pageAttributes];

	page.view.frame = self.view.bounds;
	page.delegate = self;

	NSArray <MADDocumentPageController *> *pages = @[page];
	[self setViewControllers: pages
				   direction: UIPageViewControllerNavigationDirectionForward
					animated: animated
				  completion: nil];

	MADLabelStatus *labelStatus = nil;
	NSUInteger statusLabelIndex;
	statusLabelIndex = [self.toolbarItems indexOfObjectPassingTest:^BOOL(__kindof UIBarButtonItem * _Nonnull obj, NSUInteger __unused idx, BOOL * _Nonnull __unused stop) {
		return [obj.customView isKindOfClass:[MADLabelStatus class]];
	}];

	if (statusLabelIndex == NSNotFound) {
		NSMutableArray <__kindof UIBarButtonItem *> *toolbarItems = self.toolbarItems.mutableCopy;
		labelStatus = [[MADLabelStatus alloc] initWithFrame: CGRectMake(CGPointZero.x, CGPointZero.y, 30.0, 44.0)];

		UIBarButtonItem *buttonStatus = [[UIBarButtonItem alloc] initWithCustomView:labelStatus];
		[toolbarItems insertObject: buttonStatus atIndex: 0];
		[self setToolbarItems: toolbarItems animated:animated];
		self.labelStatus = labelStatus;
	}
	if (labelStatus == nil) {
		labelStatus = self.labelStatus;
	}
	if (labelStatus != nil) {
		labelStatus.userInteractionEnabled = YES;
		if (self.pageEntryTapRecognizer == nil) {
			UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
																				  action:@selector(handlePageStatusTap:)];
			tap.numberOfTapsRequired = 1;
			self.pageEntryTapRecognizer = tap;
		}
		if (self.pageEntryTapRecognizer.view != labelStatus) {
			[labelStatus addGestureRecognizer:self.pageEntryTapRecognizer];
		}
		labelStatus.accessibilityHint = NSLocalizedString(@"Double-tap to go to a page.",
			@"Accessibility hint on the Viewer status label explaining direct page entry.");
	}

	UIBarButtonItem *buttonRefresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem: UIBarButtonSystemItemRefresh
																				   target: self
																				   action: @selector(refresh:)];
	[MADThemeManager applyAppearanceToBarButtonItem:buttonRefresh traitCollection:self.traitCollection];

	UIBarButtonItem *buttonDone = [[UIBarButtonItem alloc] initWithBarButtonSystemItem: UIBarButtonSystemItemDone
																				target: nil
																				action: @selector(done:)];
	[MADThemeManager applyAppearanceToBarButtonItem:buttonDone traitCollection:self.traitCollection];

	[self.navigationController setToolbarHidden:NO animated:animated];

	self.lastRenderErrorSignature = nil;
	[labelStatus clearErrorStatus];

	[self updateTimeSinceLastRefresh:self];
	
	buttonRefresh.enabled = YES;
	buttonDone.enabled = YES;
	self.barButtonItemRefresh = buttonRefresh;
	[self rebuildPaperSizeBarButtonItem];

	[self.navigationItem setRightBarButtonItems: @[buttonRefresh, self.barButtonItemPaperSize] animated: YES];
	[self.navigationItem setLeftBarButtonItem: buttonDone animated: YES];

	// The reload below formats the report, and on a large document that takes a couple
	// of seconds.  The refresh button has nothing to do until it finishes -- and a
	// refresh started mid-format would set a second format going against the same
	// document -- so it is disabled for the run.  The reload's -finishReload: restores
	// it through -setDisplayActive; registering the observer gives the finish a second
	// path through -operationDidFinish:, whose !_refreshing branch was written for this
	// operation but never reached because nothing ever registered it.
	if (document.currentResult == nil) {
		// First use, an obsolete cache, or a damaged publication: show a
		// localized, accessible Refresh-required state and do not start a
		// network refresh automatically just because the Viewer appeared.
		NSString *message = [self.class refreshRequiredMessageForLoadState:document.publicationLoadState];
		[labelStatus clearErrorStatus];
		[labelStatus displayErrorStatus:message detail:nil];
		buttonRefresh.enabled = YES;
		_refreshing = NO;
		_startedRefresh = NO;
		self.pageSlider.numberOfPages = 0;
		_currentLocation.totalPages = 0;
		return;
	}
	[self cancelActiveRefresh];
	self.activeReloadOperation = reload;
	buttonRefresh.enabled = NO;
	[labelStatus clearErrorStatus];
	if (document.isCurrentResultStaleForQueryChange || [document isCurrentResultIncompleteForCurrentLayout]) {
		if ([document canDesignPreviewCurrentResult]) {
			// The prior rows still describe the same rows; show the new layout as a
			// clearly labelled design preview.  The label's error status keeps this
			// notice ahead of progress updates until the user starts a refresh, and
			// export stays refused for the stale or incomplete result.
			[labelStatus displayErrorStatus:[self.class staleQueryPreviewMessage] detail:nil];
		} else {
			// A changed source, parameter, join, grouping, DISTINCT or ambiguous
			// mapping cannot reuse the prior rows: refuse the preview and require a
			// user-triggered refresh instead of showing stale pages.
			[labelStatus displayErrorStatus:[self.class staleQueryRequiresRefreshMessage] detail:nil];
			buttonRefresh.enabled = YES;
			_refreshing = NO;
			_startedRefresh = NO;
			self.pageSlider.numberOfPages = 0;
			_currentLocation.totalPages = 0;
			return;
		}
	} else {
		[labelStatus updateRefreshStarted];
	}
	[reload addObserver:self];
	[self.refreshQueue addOperation:reload];
}

- (void)willMoveToParentViewController:(nullable UIViewController *)parent {
	[super willMoveToParentViewController:parent];
	if (parent == nil) {
		[self cancelActiveRefresh];
		[self.visiblePageAggregateScheduler invalidate];
	}
}

- (void)viewDidDisappear:(BOOL)animated {
	[super viewDidDisappear:animated];
	self.pageSlider.sliderDelegate = nil;
	self.dataSource = nil;
	self.delegate = nil;
	[self.navigationItem setRightBarButtonItem:nil];
	[self timerDealloc];
	BOOL leaving = self.isMovingFromParentViewController || self.isBeingDismissed ||
		self.navigationController.isMovingFromParentViewController ||
		self.navigationController.isBeingDismissed ||
		(self.tabBarController != nil &&
		 (self.tabBarController.isMovingFromParentViewController || self.tabBarController.isBeingDismissed));
	if (leaving) {
		[self cancelActiveRefresh];
		[self.visiblePageAggregateScheduler invalidate];
	}
}

- (void)viewWillLayoutSubviews {
	[super viewWillLayoutSubviews];
	CGFloat nonSliderButtonsWidth = CGSizeZero.width;
	NSUInteger counter = 0;
	
	NSArray<UIBarButtonItem *> *items = self.navigationController.toolbar.items;
	for (UIBarButtonItem *barButtonItem in items) {
		UIView *view = [barButtonItem valueForKey:NSStringFromSelector(@selector(view))];
		if (view != nil) {
			nonSliderButtonsWidth += (view ? view.frame.size.width : CGSizeZero.width) + MADBarButtonItemsMargin;
		} else {
			nonSliderButtonsWidth += barButtonItem.width;
		}
		counter++;
	}
	[self.pageSlider setNeedsLayout];
	[self.view bringSubviewToFront:self.pageSlider];
	self.labelStatus.bounds = CGRectMake(CGPointZero.x, CGPointZero.y, 230.0, 44.0);
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
}

#pragma mark -
#pragma mark UIViewControllerTransitioningDelegate

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController * __unused)dismissed {
	return self;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForPresentedController:(UIViewController * __unused)presented
																  presentingController:(UIViewController * __unused)presenting
																	  sourceController:(UIViewController * __unused)source {
	return self;
}

- (void)presentationTransitionWillBegin { }
- (void)presentationTransitionDidEnd:(BOOL __unused)completed { }
- (void)dismissalTransitionWillBegin { }
- (void)dismissalTransitionDidEnd:(BOOL __unused)completed { }

#pragma mark -
#pragma mark UIViewControllerContextTransitioning

- (NSTimeInterval)transitionDuration:(nullable id <UIViewControllerContextTransitioning> __unused)transitionContext {
	return 3.0;
}

- (void)animateTransition:(id <UIViewControllerContextTransitioning>)transitionContext {
	self.pageSlider.alpha = 0.0f;
	NSTimeInterval transitionDuration = [self transitionDuration:transitionContext];
	[UIView animateWithDuration:transitionDuration animations:^{
		self.pageSlider.alpha = 1.0f;
	} completion:^(BOOL __unused finished) {
		[transitionContext completeTransition:![transitionContext transitionWasCancelled]];
	}];
}

#pragma mark -
#pragma mark UIContentContainer

- (void)willTransitionToTraitCollection: (UITraitCollection *)newCollection withTransitionCoordinator: (id<UIViewControllerTransitionCoordinator>)coordinator {
	[super willTransitionToTraitCollection: newCollection withTransitionCoordinator: coordinator];
	[coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> __unused context) {
	} completion:^(id<UIViewControllerTransitionCoordinatorContext> __unused context) { }];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
	[super traitCollectionDidChange:previousTraitCollection];
	[self updateNavigationPrompt:previousTraitCollection != nil];
	if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
		[MADThemeManager applyAppearanceToBarButtonItem:self.barButtonItemRefresh traitCollection:self.traitCollection];
	}
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
	[super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
	[coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> __unused context) {
		[self.navigationController.toolbar setNeedsLayout];
		[self.navigationItem.titleView sizeToFit];
		[self.pageSlider setNeedsLayout];
	} completion:^(id<UIViewControllerTransitionCoordinatorContext> __unused context) {
		[self.navigationController.toolbar setNeedsLayout];
		[self.navigationItem.titleView sizeToFit];
		[self.pageSlider setNeedsLayout];
	}];
}

#pragma mark -
#pragma mark MADPageSliderDelegate

- (void)sliderDidChangeToPage:(NSUInteger)page {
	[self moveToPageAtIndex:page];
}

#pragma mark -
#pragma mark Overrides

- (MADTabBarController *)tabBarController {
	return (MADTabBarController *)self.navigationController.tabBarController;
}

- (MADDateFromTimeFormatter *)dateTimeFormatter {
	if (_dateTimeFormatter == nil) {
		MADDateFromTimeFormatter *dateTimeFormatter = [[MADDateFromTimeFormatter alloc] init];
		_dateTimeFormatter = dateTimeFormatter;
	}
	return _dateTimeFormatter;
}

+ (NSString *)Title { return @"MAD Viewer"; }

- (NSString *)title { return [self.class Title]; }

#pragma mark - MTTabBarImageProtocol

+ (UIImage *)TabBarImage {
	return [UIImage imageNamed:MADImageBarButtonItemMadViewer8];
}

- (nullable MADDocumentPageController *)visiblePageViewController {
	id result = self.viewControllers.count > 0 ? self.viewControllers[0] : nil;
	return result;
}

- (BOOL)moveToPageAtIndex:(NSUInteger)index {
	
	BOOL success;
	if ((success = ((unsigned long)index != _currentLocation.currentPage && index != NSNotFound))) {
		
		MADDocumentPageController *visiblePageViewController = [self visiblePageViewController];
		_currentLocation.currentPage = index;
		
		[self.labelStatus updatePageStatus: _currentLocation];

		MADDocumentScroller *documentScroller = visiblePageViewController.documentScroller;
		MADPageViewAttributes *pageAttributes = [[MADPageViewAttributes alloc] initWithPosition: _currentLocation
																						   size: self.document.paperSize];
		CGFloat zoomScale = documentScroller.zoomScale;
		CGPoint contentOffset = documentScroller.contentOffset;
		if (documentScroller == nil || documentScroller.window == nil) {
			// Rapid scrubbing can replace a page controller before its scroll view
			// has laid out.  Carry the intended viewport from the page attributes so
			// zoom survives the page swap instead of collapsing to default scale.
			MADPageViewAttributes *previousAttributes = visiblePageViewController.pageViewAttributes;
			if (previousAttributes.zoomScaleInital > 0.0) {
				zoomScale = (CGFloat)previousAttributes.zoomScaleInital;
			}
			contentOffset = previousAttributes.contentOffsetInital;
		}
		if (zoomScale > 0.0) {
			pageAttributes.zoomScaleInital = zoomScale;
		}
		pageAttributes.contentOffsetInital = contentOffset;
		pageAttributes.contentScaleFactor = visiblePageViewController.documentView.contentScaleFactor;
		
		MADDocumentPageController *pageOne = [[MADDocumentPageController alloc] initWithDocument: self.document
																			  andPageAttributtes: pageAttributes];

		pageOne.view.frame = self.view.bounds;
		pageOne.view.backgroundColor = [self.view.backgroundColor copy];
		pageOne.delegate = self;

		[self.view bringSubviewToFront: self.pageSlider];
 
		_updatingOfTimerIsPaused = NO;
		if (self.activeRefreshOperation == nil && self.activeReloadOperation == nil) {
			_refreshing = NO;
		}
		NSArray <MADDocumentPageController *> *pages = @[pageOne];
		[self setViewControllers: pages
					   direction: UIPageViewControllerNavigationDirectionForward
						animated: NO
					  completion: ^(BOOL finished) {
			if (finished) {
				[pageOne.view setNeedsDisplay];
			}
		}];
	}
	return success;
}

- (MADDocumentPageController *)currentPageviewController {
	return [self pageViewControllerAtIndex: _currentLocation.currentPage];
}

- (MADDocumentPageController *)pageViewControllerAtIndex:(NSUInteger)index {
	return index < self.viewControllers.count ? self.viewControllers[index] : self.viewControllers.lastObject;
}

#pragma mark -
#pragma mark UI Updates

- (void)setDisplayActive {
	self.pageingEnabled = YES;
	self.tabBarItemsEnabled = YES;
	self.pageSlider.enabled = YES;
	self.barButtonItemActivity.enabled = YES;
	_refreshing = NO;
	_updatingOfTimerIsPaused = NO;

	UIBarButtonItem *buttonRefresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem: UIBarButtonSystemItemRefresh
																				   target: self
																				   action: @selector(refresh:)];
	[MADThemeManager applyAppearanceToBarButtonItem:buttonRefresh traitCollection:self.traitCollection];
	buttonRefresh.enabled = YES;
	self.barButtonItemRefresh = buttonRefresh;
	[self rebuildPaperSizeBarButtonItem];
	self.barButtonItemPaperSize.enabled = YES;
	[self.navigationItem setRightBarButtonItems: @[buttonRefresh, self.barButtonItemPaperSize]
									   animated: YES];
	// A refresh invalidates the visible-page scheduler when it starts.  If the
	// refresh fails without installing a new page, an existing page may still be
	// displaying the pending placeholder that invalidation discarded; redraw it so
	// the page requests the aggregate again instead of being stranded on the
	// placeholder.  A page replaced by -finishReload has no pending draw yet.
	[self redrawVisiblePageIfPendingAggregate];
}

- (void)redrawVisiblePageIfPendingAggregate {
	MADDocumentPageController *visible = [self visiblePageViewController];
	if (![visible isKindOfClass:[MADDocumentPageController class]]) return;
	MADReportPageView *pageView = (MADReportPageView *)visible.documentView;
	if ([pageView isKindOfClass:[MADReportPageView class]] && pageView.hasPendingAggregate) {
		[pageView setNeedsDisplay];
	}
}

- (void)setDisplayInactive {
	[self.visiblePageAggregateScheduler invalidate];
	self.pageingEnabled = NO;
	self.tabBarItemsEnabled = NO;
	self.pageSlider.enabled = NO;
	self.barButtonItemActivity.enabled = NO;
	_refreshing = YES;
	_updatingOfTimerIsPaused = NO;

	self.barButtonItemRefresh.enabled = NO;
	self.barButtonItemPaperSize.enabled = NO;

	UIActivityIndicatorView *activityIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle: UIActivityIndicatorViewStyleMedium];
	activityIndicator.hidden = NO;
	activityIndicator.hidesWhenStopped = NO;
	activityIndicator.color = [MADColorEverydayApps newColorRed];

	UIBarButtonItem *barButtonItem = [[UIBarButtonItem alloc] initWithCustomView:activityIndicator];
	[activityIndicator startAnimating];
	if (self.barButtonItemPaperSize != nil) {
		[self.navigationItem setRightBarButtonItems: @[barButtonItem, self.barButtonItemPaperSize]
										   animated: YES];
	} else {
		[self.navigationItem setRightBarButtonItem: barButtonItem
										  animated: YES];
	}
}

- (void)setPageingEnabled:(BOOL)enabled {
	NSArray *gestureRecognizers = self.gestureRecognizers;
	[gestureRecognizers enumerateObjectsUsingBlock:^(UIGestureRecognizer * _Nonnull gestureRecognizer, NSUInteger __unused idx, BOOL * _Nonnull __unused stop) {
		gestureRecognizer.enabled = enabled;
	}];
}

- (void)setTabBarItemsEnabled:(BOOL)enabled {
	NSArray <UITabBarItem *> *tabBarItems = self.tabBarController.tabBar.items;
	[tabBarItems enumerateObjectsWithOptions:NSEnumerationConcurrent usingBlock:^(UITabBarItem * _Nonnull tabBarItem, NSUInteger __unused idx, BOOL * _Nonnull __unused stop) {
		[[NSOperationQueue mainQueue] addOperationWithBlock:^{ tabBarItem.enabled = enabled; }];
	}];
}

#pragma mark -
#pragma mark Actions

- (void)selectPaperType:(MTPaperType)paperType {
	_selectedPaperType = paperType;
	[self rebuildPaperSizeBarButtonItem];
}

- (void)rebuildPaperSizeBarButtonItem {
	MTPaperType currentSelected = _selectedPaperType ?: MTPaperTypeLetter;
	NSMutableArray<UIMenuElement *> *actions = [[NSMutableArray alloc] init];
	__weak typeof(self) weakSelf = self;
	for (NSNumber *typeNum in [MTPaper standardPaperTypes]) {
		MTPaperType type = (MTPaperType)typeNum.integerValue;
		NSString *title = [MTPaper displayNameForPaperType:type];
		UIAction *action = [UIAction actionWithTitle:title
											   image:nil
										  identifier:nil
											 handler:^(__kindof UIAction * __unused act) {
			[weakSelf selectPaperType:type];
		}];
		action.state = (type == currentSelected) ? UIMenuElementStateOn : UIMenuElementStateOff;
		[actions addObject:action];
	}
	UIMenu *menu = [UIMenu menuWithTitle:@"Page Size" children:actions];
	NSString *buttonTitle = [MTPaper shortDisplayNameForPaperType:currentSelected];
	if (self.barButtonItemPaperSize == nil) {
		self.barButtonItemPaperSize = [[UIBarButtonItem alloc] initWithTitle:buttonTitle menu:menu];
	} else {
		self.barButtonItemPaperSize.title = buttonTitle;
		self.barButtonItemPaperSize.menu = menu;
	}
	[MADThemeManager applyAppearanceToBarButtonItem:self.barButtonItemPaperSize traitCollection:self.traitCollection];
}

- (IBAction)refresh:(id __unused)sender {
	_didRefreshBeforeReaload = YES;
	
	if (_refreshing == NO) {
		_startedRefresh = YES;
		_refreshing = YES;

		_renderedPaperType = _selectedPaperType ?: MTPaperTypeLetter;
		[self.document setPaperType:_renderedPaperType];

		[self setDisplayInactive];
		[self timerDealloc];

		self.lastRenderErrorSignature = nil;
		MADLabelStatus *labelStatus = self.labelStatus;
		[labelStatus clearErrorStatus];
		[labelStatus updateRefreshStarted];
		
		MADocument *document = self.document;
		MADOperationRefreshReload *refresh = [[MADOperationRefreshReload alloc] initWithDocument: document
																				  viewController: self
																			  databaseConnection: document.database.databaseConnection];
		MADRefreshOperationReload *previousReload = self.activeReloadOperation;
		self.activeReloadOperation = nil;
		[previousReload cancel];
		self.lastFinishedRefreshOperation = nil;
		self.lastFinishedReloadOperation = nil;
		self.activeRefreshOperation = refresh;
		[refresh addObserver:self];

		__weak MADViewerController *weakSelf = self;
		__weak MADOperationRefreshReload *weakRefresh = refresh;
		refresh.completionBlock = ^{
			__weak MADViewerController *weakViewer = weakSelf;
			MADOperationRefreshReload *strongRefresh = weakRefresh;
			if (strongRefresh != nil) {
				dispatch_block_t finish = ^{
					MADViewerController *strongSelf = weakViewer;
					if (strongSelf == nil) return;
					if (strongSelf.activeRefreshOperation == strongRefresh) {
						strongSelf->_refreshing = NO;
						strongSelf.lastFinishedRefreshOperation = strongRefresh;
						strongSelf.lastFinishedReloadOperation = nil;
						strongSelf.activeRefreshOperation = nil;
					}
				};
				if ([NSThread isMainThread]) {
					finish();
				} else {
					dispatch_async(dispatch_get_main_queue(), finish);
				}
			}
			[MADBarcodeCache.sharedCache flush];
		};
		[self.refreshQueue addOperation:refresh];
	}
}

- (IBAction)zoomToActualSize:(id __unused)sender {
	MADDocumentPageController *visiblePage = [self visiblePageViewController];
	[visiblePage.documentScroller setZoomScale:1.0 animated:YES];
}

- (IBAction)zoomToFit:(id __unused)sender {
	MADDocumentPageController *visiblePage = [self visiblePageViewController];
	CGSize paperSize = self.document.paperSize;
	CGSize boundsSize = visiblePage.documentScroller.bounds.size;
	if (paperSize.width > 0.0 && paperSize.height > 0.0 && boundsSize.width > 40.0 && boundsSize.height > 40.0) {
		CGFloat fitScale = MIN((boundsSize.width - 32.0) / paperSize.width,
							   (boundsSize.height - 32.0) / paperSize.height);
		[visiblePage.documentScroller setZoomScale:MAX(0.25, MIN(4.0, fitScale)) animated:YES];
	}
}

- (IBAction)zoomToFullScreen:(id __unused)sender { }

#pragma mark -
#pragma mark UIPageViewControllerDataSrouce

- (UIViewController *)pageViewController:(MADViewerController * __unused)viewerViewController
	   viewControllerAfterViewController:(MADDocumentPageController *)pageViewControllerLast {
	MADDocumentPageController *result = nil;

	NSUInteger visiblePageNumber = 0;
	pageViewControllerLast.view.autoresizingMask = UIViewAutoresizingFlexibleHeight |
												   UIViewAutoresizingFlexibleWidth;
	pageViewControllerLast.view.translatesAutoresizingMaskIntoConstraints = YES;
	
	if (pageViewControllerLast != nil &&
		[pageViewControllerLast respondsToSelector:@selector(pageNumber)]) {
		visiblePageNumber = pageViewControllerLast.pageViewAttributes.pageNumber;
	}
	
	if (visiblePageNumber + 1 <= _currentLocation.totalPages) {
		
		UIScrollView *documentScroller = pageViewControllerLast.documentScroller;

		MADPageViewAttributes *pageAttributes;
		pageAttributes = [[MADPageViewAttributes alloc] initWithCurrentPage: visiblePageNumber + 1
																	  total: _currentLocation.totalPages
																	   size: self.document.paperSize];
		pageAttributes.zoomScaleInital = documentScroller.zoomScale;
		pageAttributes.contentOffsetInital = documentScroller.contentOffset;
		pageAttributes.contentScaleFactor = pageViewControllerLast.documentView.contentScaleFactor;

		result = [[MADDocumentPageController alloc] initWithDocument: self.document
													andPageAttributtes: pageAttributes];
		result.delegate = self;
		result.view.backgroundColor = self.view.backgroundColor;
		result.view.frame = self.view.bounds;
		result.view.autoresizingMask = MADViewAutoresizingFlexable();
		result.view.translatesAutoresizingMaskIntoConstraints = YES;
	}
	return result;
}

- (UIViewController *)pageViewController:(MADViewerController * __unused)viewerViewController
	  viewControllerBeforeViewController:(MADDocumentPageController *)pageViewControllerPrevious {
	MADDocumentPageController *result = nil;
	
	NSUInteger visiblePageNumber = 0;
	
	if (pageViewControllerPrevious != nil && [pageViewControllerPrevious respondsToSelector:@selector(pageNumber)]) {
		visiblePageNumber = pageViewControllerPrevious.pageViewAttributes.pageNumber;
	}
	if (visiblePageNumber - 1 > 0) {
		
		UIScrollView *documentScroller = pageViewControllerPrevious.documentScroller;
		MADPageViewAttributes *pageAttributes;
		pageAttributes = [[MADPageViewAttributes alloc] initWithCurrentPage: visiblePageNumber - 1
																	  total: _currentLocation.totalPages
																	   size: self.document.paperSize];
		pageAttributes.zoomScaleInital = documentScroller.zoomScale;
		pageAttributes.contentOffsetInital = documentScroller.contentOffset;
		pageAttributes.contentScaleFactor = pageViewControllerPrevious.documentView.contentScaleFactor;

		result = [[MADDocumentPageController alloc] initWithDocument: self.document
													andPageAttributtes: pageAttributes];
		result.view.backgroundColor = self.view.backgroundColor;

		result.delegate = self;
		result.view.frame = self.view.bounds;
		result.view.autoresizingMask = MADViewAutoresizingFlexable();
		result.view.translatesAutoresizingMaskIntoConstraints = YES;
	}

	return result;
}

#pragma mark -
#pragma mark UIPageViewControllerDelegate

- (void)pageViewController:(MADViewerController *)pageViewController
		didFinishAnimating:(BOOL)finished previousViewControllers:(NSArray * __unused)previousViewControllers
	   transitionCompleted:(BOOL)completed {

	if (completed || finished) {
		pageViewController->_pageIsAnimating = NO;

		if (pageViewController.viewControllers.count > 0) {
			MADDocumentPageController *viewController = pageViewController.viewControllers[0];
			pageViewController->_currentLocation.currentPage = viewController.pageViewAttributes.pageNumber - 1;
			MADLabelStatus *labelStatus = self.labelStatus;
			[labelStatus updatePageStatus: _currentLocation];
			[pageViewController.pageSlider setCurrentPageIndex:pageViewController->_currentLocation.currentPage
													  animated:YES];
		}
	}
}

- (void)pageViewController:(MADViewerController *)pageViewController
							willTransitionToViewControllers:(NSArray * __unused)pendingViewControllers {
	pageViewController->_pageIsAnimating = YES;
}

- (UIPageViewControllerSpineLocation)pageViewController:(MADViewerController *)pageViewController
				   spineLocationForInterfaceOrientation:(UIInterfaceOrientation __unused)orientation {
	pageViewController->_pageIsAnimating = NO;
	return UIPageViewControllerSpineLocationMin;
}

#pragma mark -
#pragma mark Direct page entry

- (void)handlePageStatusTap:(UITapGestureRecognizer * __unused)sender {
	if (self.presentedViewController != nil || self.document == nil) return;
	NSUInteger totalPages = _currentLocation.totalPages;
	if (totalPages == 0) return;
	NSString *title = NSLocalizedString(@"Go to Page", @"Alert title for direct page entry from the Viewer status label.");
	NSString *total = [NSNumberFormatter localizedStringFromNumber:@((long long)totalPages)
													 numberStyle:NSNumberFormatterDecimalStyle] ?: @"";
	NSString *message = [NSString localizedStringWithFormat:
		NSLocalizedString(@"Enter a page number from 1 to %@.",
			@"Direct page entry message; %@ is the grouped total page count."), total];
	UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
																   message:message
															preferredStyle:UIAlertControllerStyleAlert];
	NSUInteger currentPageNumber = _currentLocation.currentPage + 1;
	[alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
		textField.keyboardType = UIKeyboardTypeNumberPad;
		textField.text = [NSString stringWithFormat:@"%lu", (unsigned long)currentPageNumber];
	}];
	[alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", @"Alert button that dismisses direct page entry.")
											  style:UIAlertActionStyleCancel
											handler:nil]];
	__weak MADViewerController *weakSelf = self;
	__weak UIAlertController *weakAlert = alert;
	[alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Go", @"Alert button that confirms the entered page number.")
											  style:UIAlertActionStyleDefault
											handler:^(UIAlertAction * __unused action) {
		MADViewerController *strongSelf = weakSelf;
		UIAlertController *strongAlert = weakAlert;
		if (strongSelf == nil) return;
		UITextField *field = strongAlert.textFields.firstObject;
		[strongSelf goToPageNumberText:field.text];
	}]];
	[self presentViewController:alert animated:YES completion:nil];
}

+ (NSUInteger)pageNumberFromText:(nullable NSString *)text {
	if (text.length == 0) return 0;
	NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (trimmed.length == 0) return 0;
	NSLocale *locale = NSLocale.currentLocale;
	NSString *groupingSeparator = [locale objectForKey:NSLocaleGroupingSeparator] ?: @",";
	NSMutableString *digits = [NSMutableString stringWithCapacity:trimmed.length];
	NSUInteger index = 0;
	while (index < trimmed.length) {
		NSRange range = [trimmed rangeOfComposedCharacterSequenceAtIndex:index];
		NSString *character = [trimmed substringWithRange:range];
		unichar c = [trimmed characterAtIndex:index];
		if (c >= '0' && c <= '9') {
			[digits appendFormat:@"%C", c];
		} else if (c == ' ' || c == '\t' || c == 0x00A0 || c == 0x202F) {
			// Whitespace between grouped digits is ignored.
		} else if ([character isEqualToString:groupingSeparator] ||
				   [character isEqualToString:@","] || [character isEqualToString:@"."]) {
			// Grouping separators are accepted; non-digits such as a decimal
			// separator with following digits still parse as grouping here only
			// when no other characters remain.
		} else {
			return 0;
		}
		index += range.length;
	}
	if (digits.length == 0 || digits.length > 18) return 0;
	long long value = digits.longLongValue;
	if (value < 1) return 0;
	return (NSUInteger)value;
}

- (BOOL)goToPageNumberText:(nullable NSString *)text {
	NSUInteger totalPages = _currentLocation.totalPages;
	if (totalPages == 0) return NO;
	NSUInteger pageNumber = [self.class pageNumberFromText:text];
	if (pageNumber == 0 || pageNumber > totalPages) return NO;
	NSUInteger pageIndex = pageNumber - 1;
	NSInteger previousPage = _currentLocation.currentPage;
	[self moveToPageAtIndex:pageIndex];
	if (_currentLocation.currentPage != pageIndex && pageIndex != (NSUInteger)previousPage) return NO;
	[self.pageSlider setCurrentPageIndex:pageIndex animated:NO];
	[self.labelStatus updatePageStatus:_currentLocation];
	return YES;
}

#pragma mark -
#pragma mark Status Label

- (void)updateTimeSinceLastRefresh:(id __unused)sender {
	MADLabelStatus *labelStatus = self.labelStatus;
	if (labelStatus.isDisplayingErrorStatus) {
		[self timerDealloc];
		return;
	}
	MTDateResolution resolution;
	
	if (_lastCacheDate == nil) {
		// The time shown is the generation's publication time, persisted in the
		// receipt/telemetry, so an offline reopen keeps the original refresh time
		// instead of the cache file's copy or extraction timestamp.
		MADocument *document = self.document;
		_lastCacheDate = [[document publishedAtForResult:document.currentResult] copy];
		if (_lastCacheDate == nil) {
			if (document.currentResult == nil) {
				NSString *required = [self.class refreshRequiredMessageForLoadState:document.publicationLoadState];
				[labelStatus displayErrorStatus:required detail:nil];
			} else {
				[labelStatus displayNoCache];
			}
			return;
		}
	}

	MTPair *dateStringAndInterval = [self.dateTimeFormatter stringWithTimeIntervalSinceDate:_lastCacheDate];
	[labelStatus updateStatusWithTime:dateStringAndInterval.former];
	resolution = ((NSNumber *)dateStringAndInterval.latter).shortValue;

	if (self.timerLabelTimeSinceRefreh != nil) {
		if ([self.timerLabelTimeSinceRefreh respondsToSelector:@selector(isValid)]) {
			if ((self.timerLabelTimeSinceRefreh).valid) {
				[self.timerLabelTimeSinceRefreh invalidate];
			}
		}
		self.timerLabelTimeSinceRefreh = nil;
	}
	
	NSTimer *t = [NSTimer scheduledTimerWithTimeInterval: [MADDateFromTimeFormatter timeIntervalForResolution:resolution]
												  target: self
												selector: @selector(updateTimeSinceLastRefresh:)
												userInfo: nil repeats: NO];
	self.timerLabelTimeSinceRefreh = t;
}

#pragma mark -
#pragma mark Report Notifications

- (void)reportFormatterDidFormatPage:(NSNotification *)sender {
	id formatter = sender.object;
	MADocument *document = self.document;
	if (formatter != nil && document != nil && document.reportFormatter != nil &&
		formatter != document.reportFormatter) {
		return;
	}
	NSNumber *pageNumber = sender.userInfo[MTDatabaseNumberOfPagesFormattedKey];
	if (![pageNumber isKindOfClass:[NSNumber class]]) return;
	[self.labelStatus updateRecordsReadStatusWithNumberOfPagesFormatted:pageNumber];
}

- (void)reportDocumentDidReadRows:(NSNotification *)sender {
	MADocument *document = self.document;
	id source = sender.object;
	if (source != nil && document != nil && document.database != nil && source != document.database) {
		return;
	}
	NSNumber *rowNumber = sender.userInfo[MADDatabaseNumberOfRowsReadKey];
	if (![rowNumber isKindOfClass:[NSNumber class]]) return;
	[self.labelStatus updateRecordsReadStatusWithNumberOfRecordsRead:rowNumber];
}

#pragma mark -
#pragma mark MADOperationObserver

- (void)operationDidStart:(MADOperation *)operation {
	if ([operation isKindOfClass:[MADOperationRefreshReload class]]) {
		__weak MADViewerController *weakSelf = self;
		dispatch_block_t updateUIBlock = ^{
			MADViewerController *strongSelf = weakSelf;
			if (strongSelf == nil || ![strongSelf isCurrentDeliveryOperation:operation]) return;
			[strongSelf.pageSlider setEnabled:NO];
			[strongSelf.pageSlider setNeedsLayout];
			[strongSelf.pageSlider setNeedsDisplay];
		};
		if ([NSThread isMainThread]) {
			updateUIBlock();
		} else {
			dispatch_async(dispatch_get_main_queue(), updateUIBlock);
		}
	}
}

- (void)operation:(MADOperation * __unused)operation didProduceOperation:(NSOperation * __unused)newOperation { }

- (BOOL)hasDisplayedPreviousResult {
	MADocument *document = self.document;
	if (document == nil) return NO;
	return self.lastRenderError == nil &&
		document.currentResult != nil &&
		self.printPageRendererReport != nil;
}

- (nullable NSDate *)previousResultRefreshDate {
	MADocument *document = self.document;
	MADDataResult *result = document.currentResult;
	if (result == nil) return nil;
	return [document refreshTelemetryForResult:result].publishedAt;
}

- (void)presentAlertWithTitle:(NSString *)title message:(nullable NSString *)message {
	if (self.document == nil) return;
	if (self.viewIfLoaded.window == nil) return;
	UIViewController *presentingVC = self.presentedViewController ?: self;
	if ([presentingVC isKindOfClass:[UIAlertController class]]) return;
	if (presentingVC.presentedViewController != nil) return;
	UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
																   message:message
															preferredStyle:UIAlertControllerStyleAlert];
	UIAlertAction *okAction = [UIAlertAction actionWithTitle:NSLocalizedString(@"OK", @"Alert button that dismisses the message.")
													   style:UIAlertActionStyleDefault
													 handler:nil];
	[alert addAction:okAction];
	[presentingVC presentViewController:alert animated:YES completion:nil];
}

- (void)showRefreshFailureWithError:(NSError *)error {
	if (self.document == nil) return;
	BOOL hasPrevious = [self hasDisplayedPreviousResult];
	NSDate *previousDate = [self previousResultRefreshDate];
	NSString *status = [self.class refreshFailureStatusForPreviousResult:hasPrevious
													previousRefreshDate:previousDate
																locale:nil];
	NSString *fallback = NSLocalizedString(@"Refresh failed.", @"Viewer status line: the refresh failed with no more specific reason.");
	NSString *detail = [self.class errorDetailForError:error fallback:fallback];
	[self.labelStatus displayErrorStatus:status detail:detail];
	NSString *title = NSLocalizedString(@"Could Not Refresh Report Data", @"Refresh alert title when a refresh failed.");
	NSString *fallbackMessage = NSLocalizedString(@"Could not refresh report data. Check the query and database connection settings.", @"Error: the report refresh failed with no more specific reason.");
	NSString *message = detail.length > 0 ? detail : fallbackMessage;
	[self presentAlertWithTitle:title message:message];
}

- (void)showRefreshCancellation {
	if (self.document == nil) return;
	BOOL hasPrevious = [self hasDisplayedPreviousResult];
	NSDate *previousDate = [self previousResultRefreshDate];
	NSString *status = [self.class refreshCancellationStatusForPreviousResult:hasPrevious
														 previousRefreshDate:previousDate
																	 locale:nil];
	[self.labelStatus displayErrorStatus:status detail:nil];
}

- (void)showRenderFailureWithError:(nullable NSError *)error
							  alert:(BOOL)presentAlert
					   forOperation:(nullable MADOperation *)operation {
	if (self.document == nil) return;
	NSString *message = [self.class renderFailureStatusMessage];
	NSError *failure = error ?: [NSError errorWithDomain:MADReportRenderErrorDomain
													code:MADReportRenderErrorPageBuildFailed
												userInfo:@{ NSLocalizedDescriptionKey: message }];
	NSString *detail = [self.class errorDetailForError:failure fallback:message];
	[self.labelStatus displayErrorStatus:message detail:detail];
	NSString *signature = MADViewerErrorSignature(failure);
	BOOL isNewFailure = ![signature isEqualToString:(self.lastRenderErrorSignature ?: @"")];
	self.lastRenderError = failure;
	if (!isNewFailure) return;
	self.lastRenderErrorSignature = signature;
	if (!presentAlert) return;

	__weak MADViewerController *weakSelf = self;
	dispatch_async(dispatch_get_main_queue(), ^{
		MADViewerController *strongSelf = weakSelf;
		if (!strongSelf || strongSelf.document == nil) return;
		if (operation != nil && ![strongSelf isCurrentOperation:operation]) return;
		if (![strongSelf.lastRenderErrorSignature isEqualToString:signature]) return;
		NSString *alertMessage = [detail isEqualToString:message] ? nil : detail;
		[strongSelf presentAlertWithTitle:message message:alertMessage];
	});
}

- (void)presentOperationErrors:(NSArray<NSError *> *)errors forOperation:(nullable MADOperation *)operation {
	if (self.document == nil) return;
	NSError *cancellation = nil;
	NSError *failure = nil;
	for (NSError *error in errors) {
		if ([self.class isRefreshCancellationError:error]) {
			if (cancellation == nil) cancellation = error;
		} else if (failure == nil) {
			failure = error;
		}
	}
	if (failure != nil) {
		if ([failure.domain isEqualToString:MADReportRenderErrorDomain]) {
			[self showRenderFailureWithError:failure alert:YES forOperation:operation];
		} else {
			[self showRefreshFailureWithError:failure];
		}
		return;
	}
	if (cancellation != nil) {
		[self showRefreshCancellation];
	}
}

- (void)documentPageController:(MADDocumentPageController * __unused)pageController
			 didFailToRenderPage:(NSUInteger)pageNumber
						   error:(NSError *)error {
	MADocument *document = self.document;
	if (document == nil) return;
	os_log_error(GetDesignerLog(), "Could not render report page %lu: %@", (unsigned long)pageNumber, error);
	__weak MADViewerController *weakSelf = self;
	void (^showFailure)(void) = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil || strongSelf.document != document) return;
		[strongSelf showRenderFailureWithError:error alert:YES forOperation:nil];
	};
	if ([NSThread isMainThread]) {
		showFailure();
	} else {
		dispatch_async(dispatch_get_main_queue(), showFailure);
	}
}

- (BOOL)isCurrentOperation:(nullable MADOperation *)operation {
	// UI ownership properties are main-thread confined.  A direct or unattributed
	// callback (tests, legacy notification-only paths) has no competing operation
	// identity; attributed callbacks must match the operation this viewer currently
	// owns.  A just-finished operation is still accepted for its queued terminal
	// progress delivery until a newer operation of either family or a document
	// change takes ownership, so clearing the active operation cannot drop the final
	// row count or page position.  Callers must evaluate this on the main thread and
	// re-check at the point of the actual UI mutation.
	if (operation == nil) {
		// Unattributed callbacks are legacy/test-only paths; they remain valid only
		// while no operation owns the Viewer.
		return self.activeRefreshOperation == nil && self.activeReloadOperation == nil;
	}
	BOOL refreshOwns = self.activeRefreshOperation != nil;
	BOOL reloadOwns = self.activeReloadOperation != nil;
	if ([operation isKindOfClass:[MADOperationRefreshReload class]]) {
		if (refreshOwns) return operation == self.activeRefreshOperation;
		if (reloadOwns) return NO;
		return operation == self.lastFinishedRefreshOperation;
	}
	if ([operation isKindOfClass:[MADRefreshOperationReload class]]) {
		NSOperation *owner = ((MADRefreshOperationReload *)operation).groupOperation;
		if (owner != nil) {
			if (refreshOwns) return owner == self.activeRefreshOperation;
			if (reloadOwns) return NO;
			return owner == self.lastFinishedRefreshOperation;
		}
		if (refreshOwns) return NO;
		if (reloadOwns) return operation == self.activeReloadOperation;
		return operation == self.lastFinishedReloadOperation;
	}
	return NO;
}

- (BOOL)isCurrentDeliveryOperation:(nullable MADOperation *)operation {
	// Progress, control-state and page-controller deliveries from a cancelled
	// operation are stale even if its finish callback has not cleared ownership yet.
	if (![self isCurrentOperation:operation]) return NO;
	if (operation == nil) return YES;
	if (operation.isCancelled) return NO;
	if ([operation isKindOfClass:[MADRefreshOperationReload class]]) {
		NSOperation *owner = ((MADRefreshOperationReload *)operation).groupOperation;
		if (owner != nil && owner.isCancelled) return NO;
	}
	return YES;
}

- (void)cancelActiveRefresh {
	if (![NSThread isMainThread]) {
		MADOperationRefreshReload *refresh = self.activeRefreshOperation;
		MADRefreshOperationReload *reload = self.activeReloadOperation;
		[refresh cancel];
		[reload cancel];
		__weak MADViewerController *weakSelf = self;
		dispatch_async(dispatch_get_main_queue(), ^{
			[weakSelf cancelActiveRefresh];
		});
		return;
	}
	MADOperationRefreshReload *refresh = self.activeRefreshOperation;
	MADRefreshOperationReload *reload = self.activeReloadOperation;
	self.activeRefreshOperation = nil;
	self.activeReloadOperation = nil;
	self.lastFinishedRefreshOperation = nil;
	self.lastFinishedReloadOperation = nil;
	[refresh cancel];
	[reload cancel];
	[self timerDealloc];
	@synchronized (self) {
		_refreshing = NO;
		_startedRefresh = NO;
	}
}

- (void)presentVerificationFailureWithTitle:(NSString *)title
									 error:(nullable NSError *)error
								  fallback:(nullable NSString *)fallback {
	NSString *defaultMessage = fallback ?: NSLocalizedString(@"The displayed result cannot be exported. Refresh the report before exporting.",
		@"Fallback message when a result fails verification before printing or exporting.");
	NSString *message = error.localizedDescription ?: defaultMessage;
	if (error != nil) {
		NSString *reason = error.localizedFailureReason;
		if (reason.length > 0 && ![message containsString:reason] && ![reason isEqualToString:message]) {
			message = [NSString stringWithFormat:@"%@ — %@", message, reason];
		}
	}
	[self presentAlertWithTitle:title message:message];
}

- (void)operationDidFinish:(MADOperation *)operation errors:(NSArray<NSError *> *)errors {
	NSArray<NSError *> *errorsCopy = [errors copy];
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t deliver = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		if (![strongSelf isCurrentOperation:operation]) return;
		BOOL hadErrors = errorsCopy.count > 0;
		BOOL reloadDisplayUpdate = [operation isKindOfClass:[MADOperationRefreshReload class]] ||
			([operation isKindOfClass:[MADRefreshOperationReload class]] && !strongSelf->_refreshing);
		if (hadErrors) {
			for (NSError *error in errorsCopy) {
				os_log_error(GetDesignerLog(), "Error: %@", error);
			}
			[strongSelf presentOperationErrors:errorsCopy forOperation:operation];
		}
		if ([operation isKindOfClass:[MADOperationRefreshReload class]]) {
			if (strongSelf.activeRefreshOperation == operation) {
				strongSelf.lastFinishedRefreshOperation = (MADOperationRefreshReload *)operation;
				strongSelf.lastFinishedReloadOperation = nil;
				strongSelf.activeRefreshOperation = nil;
			}
		} else if ([operation isKindOfClass:[MADRefreshOperationReload class]]) {
			if (strongSelf.activeReloadOperation == operation) {
				strongSelf.lastFinishedReloadOperation = (MADRefreshOperationReload *)operation;
				strongSelf.lastFinishedRefreshOperation = nil;
				strongSelf.activeReloadOperation = nil;
			}
		}
		strongSelf.pageSlider.enabled = YES;
		if (reloadDisplayUpdate) {
			// Do not invalidate the visible-page scheduler here.  -finishReload:
			// already invalidated it before installing the reloaded page, and this
			// terminal notification arrives after that page's first draw has queued
			// its aggregates: a second invalidation would discard the visible
			// page's result and leave it showing the pending placeholder.  Failed
			// operations never reach -finishReload, and the document result
			// generation/change revision in the scheduler context still clears
			// cached values when the published result does not match.
			strongSelf->_lastCacheDate = nil;
			strongSelf.pageSlider.numberOfPages = strongSelf->_currentLocation.totalPages;
			if (!hadErrors) {
				[strongSelf updateTimeSinceLastRefresh:nil];
			}
			[strongSelf setDisplayActive];
		}
	};
	if ([NSThread isMainThread]) {
		deliver();
	} else {
		dispatch_async(dispatch_get_main_queue(), deliver);
	}
}

#pragma mark -
#pragma mark MADOperationRefreshReloadProtocol

- (void)operation:(MADOperation *)operation didReadRows:(NSNotification *)sender {
	NSNumber *rowNumber = [sender.userInfo[MADDatabaseNumberOfRowsReadKey] copy];
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t deliver = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil || ![strongSelf isCurrentDeliveryOperation:operation]) return;
		[strongSelf.labelStatus updateRecordsReadStatusWithNumberOfRecordsRead:rowNumber];
	};
	if ([NSThread isMainThread]) deliver(); else dispatch_async(dispatch_get_main_queue(), deliver);
}

- (void)operation:(MADOperation *)operation didFormatPage:(NSNotification *)sender {
	NSNumber *pageNumber = [sender.userInfo[MTDatabaseNumberOfPagesFormattedKey] copy];
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t deliver = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil || ![strongSelf isCurrentDeliveryOperation:operation]) return;
		[strongSelf.labelStatus updateRecordsReadStatusWithNumberOfPagesFormatted:pageNumber];
	};
	if ([NSThread isMainThread]) deliver(); else dispatch_async(dispatch_get_main_queue(), deliver);
}

- (void)operationDidBeginFormatting:(MADOperation *)operation {
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t deliver = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil || ![strongSelf isCurrentDeliveryOperation:operation]) return;
		[strongSelf.labelStatus updateFormattingStarted];
	};
	if ([NSThread isMainThread]) deliver(); else dispatch_async(dispatch_get_main_queue(), deliver);
}

- (void)operation:(MADOperation *)operation updateRecordsRead:(NSUInteger)records {
	NSNumber *numberOfResults = [[NSNumber alloc] initWithUnsignedInteger:records];
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t deliver = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil || ![strongSelf isCurrentDeliveryOperation:operation]) return;
		[strongSelf.labelStatus updateRecordsReadStatusWithNumberOfRecordsRead:numberOfResults];
	};
	if ([NSThread isMainThread]) deliver(); else dispatch_async(dispatch_get_main_queue(), deliver);
}

- (void)operation:(MADOperation *)operation updatePages:(NSUInteger)numberOfPages {
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t deliver = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil || ![strongSelf isCurrentDeliveryOperation:operation]) return;
		MADLabelStatus *labelStatus = strongSelf.labelStatus;
		os_log_debug(OS_LOG_DEFAULT, "%s: pages=%lu thread=%@ labelStatus=%p operation=%p",
					 __PRETTY_FUNCTION__, (unsigned long)numberOfPages,
					 NSThread.currentThread.description, labelStatus, operation);
		if ([operation isKindOfClass:[MADRefreshOperationReload class]]) {
			strongSelf.pageSlider.numberOfPages = numberOfPages;
		}
		strongSelf->_currentLocation.totalPages = numberOfPages;
		[labelStatus updatePageStatus:strongSelf->_currentLocation];
	};
	if ([NSThread isMainThread]) deliver(); else dispatch_async(dispatch_get_main_queue(), deliver);
}

#pragma mark -
#pragma mark UIAccessibility

- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction {
	switch (direction) {

		case UIAccessibilityScrollDirectionNext:
		case UIAccessibilityScrollDirectionRight:
			return [self moveToPageAtIndex: _currentLocation.currentPage + 1 ];
			
		case UIAccessibilityScrollDirectionPrevious:
		case UIAccessibilityScrollDirectionLeft:
			return [self moveToPageAtIndex: _currentLocation.currentPage - 1 ];
			
		default:
			return NO;
	}
}

- (BOOL)accessibilityPerformEscape {
	[self.viewControllerDelegate viewControllerDidFinish:nil];
	return YES;
}

- (BOOL)isAccessibilityElement {
	return NO;
}

#pragma mark -
#pragma mark Helpers

- (void)updateNavigationPrompt:(BOOL __unused)animated {
	os_log_debug(GetDesignerLog(), "This feature is omitted.");
}

#pragma mark -
#pragma mark MADViewControllerDocumentProtocol

- (void)setDocument:(MADocument *)document {
	if (![NSThread isMainThread]) {
		__weak MADViewerController *weakSelf = self;
		dispatch_async(dispatch_get_main_queue(), ^{
			[weakSelf setDocument:document];
		});
		return;
	}
	if (_document != document) {
		[self cancelActiveRefresh];
		[self detachVisiblePageAggregateScheduler];
		self.lastFinishedRefreshOperation = nil;
		self.lastFinishedReloadOperation = nil;
		_document = document;
		self.lastRenderError = nil;
		self.lastRenderErrorSignature = nil;
		[self timerDealloc];
		[self.labelStatus clearErrorStatus];
		[self configureVisiblePageAggregateSchedulerForDocument:document];
	}
}

- (void)detachVisiblePageAggregateScheduler {
	MADVisiblePageAggregateScheduler *scheduler = _visiblePageAggregateScheduler;
	_visiblePageAggregateScheduler = nil;
	if (scheduler == nil) return;
	[scheduler invalidate];
	scheduler.deliveryHandler = nil;
	scheduler.contextProvider = nil;
	MADocument *document = _document;
	if (document != nil && document.visiblePageAggregateScheduler == scheduler) {
		document.visiblePageAggregateScheduler = nil;
	}
}

- (NSString *)visiblePageAggregateContextIdentifierForDocument:(nullable MADocument *)document {
	if (document == nil) return @"";
	MADDataResult *result = document.currentResult;
	NSString *generation = result.identifier ?: @"";
	NSString *effectiveGeneration = document.resultVerified ? generation : [@"unverified:" stringByAppendingString:generation];
	BOOL stale = document.isCurrentResultStaleForQueryChange;
	CGSize paper = document.paperSize;
	return [NSString stringWithFormat:@"%@|%lld|%lu|%.2fx%.2f|%d",
		effectiveGeneration, (long long)document.renderQueryIdentifier,
		(unsigned long)document.storeContext.changeRevision,
		(double)paper.width, (double)paper.height, stale ? 1 : 0];
}

- (void)configureVisiblePageAggregateSchedulerForDocument:(nullable MADocument *)document {
	if (document == nil) return;
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	__weak MADocument *weakDocument = document;
	__weak MADViewerController *weakSelf = self;
	scheduler.contextProvider = ^NSString * {
		MADocument *strongDocument = weakDocument;
		MADViewerController *strongSelf = weakSelf;
		if (strongDocument == nil || strongSelf == nil) return @"";
		return [strongSelf visiblePageAggregateContextIdentifierForDocument:strongDocument];
	};
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)key; (void)value; (void)error;
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil || !accepted) return;
		[strongSelf visiblePageAggregateSchedulerDidDeliverForPage:pageIndex];
	};
	self.visiblePageAggregateScheduler = scheduler;
	document.visiblePageAggregateScheduler = scheduler;
}

- (void)visiblePageAggregateSchedulerDidDeliverForPage:(NSUInteger)pageIndex {
	if (![NSThread isMainThread]) return;
	MADDocumentPageController *visible = [self visiblePageViewController];
	if (visible == nil) return;
	NSUInteger visiblePageNumber = visible.pageViewAttributes.pageNumber;
	if (visiblePageNumber == 0 || visiblePageNumber - 1 != pageIndex) return;
	MADReportPageView *pageView = (MADReportPageView *)visible.documentView;
	if (pageView == nil) return;
	[pageView setNeedsDisplay];
	UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, pageView);
}

#pragma mark -
#pragma mark Operations

- (void)operation:(MADOperation *)operation setDisplayActive:(BOOL)active {
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t apply = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		if (![strongSelf isCurrentDeliveryOperation:operation]) return;
		if (active) {
			[strongSelf setDisplayActive];
		} else {
			[strongSelf setDisplayInactive];
		}
	};
	if ([NSThread isMainThread]) {
		apply();
	} else {
		dispatch_async(dispatch_get_main_queue(), apply);
	}
}

- (void)operation:(MADOperation *)operation finishReload:(MADocument *)document {
	__weak MADViewerController *weakSelf = self;
	dispatch_block_t apply = ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		if (![strongSelf isCurrentDeliveryOperation:operation]) return;
		if (document == nil || strongSelf.document != document) return;
		if ([operation isKindOfClass:[MADRefreshOperationReload class]] &&
			strongSelf.activeReloadOperation == operation) {
			strongSelf.lastFinishedReloadOperation = (MADRefreshOperationReload *)operation;
			strongSelf.lastFinishedRefreshOperation = nil;
			strongSelf.activeReloadOperation = nil;
		}
		[strongSelf finishReload:document];
	};
	if ([NSThread isMainThread]) {
		apply();
	} else {
		dispatch_async(dispatch_get_main_queue(), apply);
	}
}

/// Main-thread-only.  The caller has already validated operation ownership and the
/// document identity at this delivery point.
- (void)finishReload:(MADocument *)document {
	if (![NSThread isMainThread]) return;
	[self.visiblePageAggregateScheduler invalidate];
	if (!self.labelStatus.isDisplayingErrorStatus) {
		self.lastRenderError = nil;
		self.lastRenderErrorSignature = nil;
	}
	MADPrintPageRenderer *printPageRenderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
	self.printPageRendererReport = printPageRenderer;

	MADPageViewAttributes *pageAttributes = [[MADPageViewAttributes alloc] initWithPosition: _currentLocation
																					   size: document.paperSize];

	MADDocumentPageController *page = [MADDocumentPageController newDocumentPageController: document
																			pageAttributes: pageAttributes];
	page.view.frame = self.view.bounds;
	page.delegate = self;

	NSArray *viewControllers = [[NSArray alloc] initWithObjects:page, nil];

	[self setViewControllers: viewControllers
				   direction: UIPageViewControllerNavigationDirectionForward
					animated: NO
				  completion: nil];

	[self setDisplayActive];
}

#pragma mark -
#pragma mark Debugging

- (id)debugQuickLookObject {
	NSMutableString *debug = [[NSMutableString alloc] init];
	NSString *classname = NSStringFromClass([self class]);
	id uppercaseClassname = [classname uppercaseString];
	[debug appendFormat:@"--%@--\n", uppercaseClassname];
	[debug appendFormat:@"Number of Pages:                  %lu\n", (unsigned long)_currentLocation.totalPages];
	[debug appendFormat:@"Current Page Index:               %lu\n", (unsigned long)_currentLocation.currentPage];
	[debug appendFormat:@"Last Cache Date:                  %@\n", _lastCacheDate];
	[debug appendFormat:@"Timer Label Time Since Refreh:    %@\n", self.timerLabelTimeSinceRefreh];
	[debug appendFormat:@"Page Slider:                      %@\n", self.pageSlider];
	[debug appendFormat:@"Bar Button Item Activity:         %@\n", self.barButtonItemActivity];
	[debug appendFormat:@"Print Page Renderer Report:       %@\n", self.printPageRendererReport];
	[debug appendFormat:@"Activity Item ProviderPdf:        %@\n", self.activityItemProviderPdf];
	[debug appendFormat:@"Refreshing:                       %@\n", _refreshing ? @"Yes" : @"No"];
	[debug appendFormat:@"Did Refresh Before Reaload:       %@\n", _didRefreshBeforeReaload ? @"Yes" : @"No"];
	[debug appendFormat:@"Activity Exporting:               %@\n", _activityExporting ? @"Yes" : @"No"];
	[debug appendFormat:@"Started Refresh:                  %@\n", _startedRefresh ? @"Yes" : @"No"];
	[debug appendFormat:@"Page is Animating:                %@\n", _pageIsAnimating ? @"Yes" : @"No"];
	[debug appendFormat:@"Updating of Timer is Paused:      %@\n", _updatingOfTimerIsPaused ? @"Yes" : @"No"];
	[debug appendFormat:@"Refresh Queue:                    %@\n", self.refreshQueue];
	return debug;
}

@end
