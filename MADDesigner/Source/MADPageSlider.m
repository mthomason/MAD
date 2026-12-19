//
//  MADPageSlider.m
//  MAD Designer
//
//  Created by Michael Thomason on 2/21/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADPageSlider.h"
#import "MADSliderPageVertical.h"
#import "MADLabelPageSlider.h"
#import <MADFoundation/madlog.h>
#import <UIKit/UIAccessibility.h>
#import <UIKit/UIColor.h>
#import <UIKit/UIScreen.h>
#import <math.h>

static const CGFloat MADSliderPaginationWidth = 44.0;
static const CGFloat MADSliderTrackMargin = 4.0;
static const NSTimeInterval MADSliderDeliveryMinimumInterval = 1.0 / 60.0;
static const NSTimeInterval MADSliderIndicatorHideDelay = 1.4;

@interface MADPageSlider ()
@property (nonatomic, strong, getter=pageSlider) MADSliderPageVertical *slider;
@property (nonatomic, strong) MADLabelPageSlider *indicatorLabel;
@property (nonatomic, strong, nullable) NSTimer *indicatorHideTimer;
@property (nonatomic, assign) BOOL scrubbing;
@property (nonatomic, assign) NSUInteger pendingPageIndex;
@property (nonatomic, assign) NSUInteger lastDeliveredPageIndex;
@property (nonatomic, assign) BOOL hasDeliveredPage;
@property (nonatomic, assign) BOOL deliveryScheduled;
@property (nonatomic, assign) uint64_t deliveryGeneration;
@property (nonatomic, assign) NSTimeInterval lastDeliveryUptime;
@property (nonatomic, assign) BOOL requestedEnabled;
@end

@implementation MADPageSlider {
	NSUInteger _numberOfPages;
}

#pragma mark - Static conversion and text

+ (NSUInteger)pageIndexForSliderValue:(float)value numberOfPages:(NSUInteger)numberOfPages {
	if (numberOfPages == 0) return NSNotFound;
	if (isnan(value)) return 0;
	if (numberOfPages == 1) return 0;
	float maximum = (float)(numberOfPages - 1);
	if (value <= 0.0f) return 0;
	if (value >= maximum) return numberOfPages - 1;
	long rounded = lroundf(value);
	if (rounded <= 0) return 0;
	if ((unsigned long)rounded >= numberOfPages) return numberOfPages - 1;
	return (NSUInteger)rounded;
}

+ (float)sliderValueForPageIndex:(NSUInteger)pageIndex numberOfPages:(NSUInteger)numberOfPages {
	if (numberOfPages == 0) return 0.0f;
	NSUInteger clamped = MIN(pageIndex, numberOfPages - 1);
	// Zero-based page index is the slider value (minimum 0, maximum pages - 1).
	return (float)clamped;
}

+ (NSString *)indicatorTextForPageIndex:(NSUInteger)pageIndex
						  numberOfPages:(NSUInteger)numberOfPages
								 locale:(nullable NSLocale *)locale {
	return [MADLabelPageSlider textForPageIndex:pageIndex
								  numberOfPages:numberOfPages
										 locale:locale];
}

#pragma mark - Init/dealloc

- (instancetype)init {
	return [self initWithFrame:CGRectZero];
}

- (instancetype)initWithFrame:(CGRect)frame {
	if (self = [super initWithFrame:frame]) {
		_numberOfPages = 0;
		_pendingPageIndex = NSNotFound;
		_lastDeliveredPageIndex = NSNotFound;
		_hasDeliveredPage = NO;
		_deliveryScheduled = NO;
		_requestedEnabled = YES;
		_scrubbing = NO;
		self.backgroundColor = UIColor.clearColor;
		self.opaque = NO;
		self.clipsToBounds = NO;
		self.isAccessibilityElement = NO;
		self.hidden = YES;
		self.userInteractionEnabled = NO;
		self.contentMode = UIViewContentModeRedraw;
		[self setupSlider];
		[self setupAccessibility];
	}
	return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
	if (self = [super initWithCoder:coder]) {
		_numberOfPages = 0;
		_pendingPageIndex = NSNotFound;
		_lastDeliveredPageIndex = NSNotFound;
		_hasDeliveredPage = NO;
		_deliveryScheduled = NO;
		_requestedEnabled = YES;
		_scrubbing = NO;
		self.backgroundColor = UIColor.clearColor;
		self.opaque = NO;
		self.clipsToBounds = NO;
		self.isAccessibilityElement = NO;
		self.hidden = YES;
		self.userInteractionEnabled = NO;
		[self setupSlider];
		[self setupAccessibility];
	}
	return self;
}

- (void)dealloc {
	_deliveryGeneration += 1;
	[_indicatorHideTimer invalidate];
	_sliderDelegate = nil;
}

#pragma mark - Setup

- (void)setupSlider {
	MADSliderPageVertical *slider = [[MADSliderPageVertical alloc] initWithFrame:CGRectZero];
	slider.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	[slider addTarget:self action:@selector(handleSliderValueChanged:) forControlEvents:UIControlEventValueChanged];
	[slider addTarget:self action:@selector(handleSliderDragEnded:) forControlEvents:UIControlEventTouchUpInside];
	[slider addTarget:self action:@selector(handleSliderDragEnded:) forControlEvents:UIControlEventTouchUpOutside];
	[slider addTarget:self action:@selector(handleSliderDragCancelled:) forControlEvents:UIControlEventTouchCancel];
	slider.enabled = NO;
	[self addSubview:slider];
	_slider = slider;

	MADLabelPageSlider *indicator = [[MADLabelPageSlider alloc] initWithFrame:CGRectZero];
	indicator.hidden = YES;
	indicator.alpha = 0.0;
	[self addSubview:indicator];
	_indicatorLabel = indicator;
}

- (void)setupAccessibility {
	self.accessibilityLabel = NSLocalizedString(@"Report page",
		@"Accessibility label for the right-edge page scrubber.");
	self.accessibilityTraits = UIAccessibilityTraitAdjustable;
	self.accessibilityElementsHidden = YES;
	self.isAccessibilityElement = NO;
}

- (MADSliderPageVertical *)pageSlider {
	if (_slider == nil) [self setupSlider];
	return _slider;
}

#pragma mark - Geometry and layout

- (void)layoutSubviews {
	[super layoutSubviews];
	UIView *superview = self.superview;
	if (superview == nil) return;
	UIEdgeInsets safeInsets = superview.safeAreaInsets;
	CGFloat width = MADSliderPaginationWidth;
	CGFloat height = MAX(0.0, superview.bounds.size.height - safeInsets.top - safeInsets.bottom);
	CGFloat maxX = superview.bounds.size.width - safeInsets.right;
	CGRect desiredFrame = CGRectMake(maxX - width, safeInsets.top, width, height);
	if (!CGRectEqualToRect(self.frame, desiredFrame)) {
		self.frame = desiredFrame;
	}
	if (!CGRectEqualToRect(self.slider.frame, self.bounds)) {
		self.slider.frame = self.bounds;
	}
	if (self.indicatorLabel.hidden == NO) {
		[self positionIndicatorLabel];
	}
}

- (void)layoutIndicatorLabel {
	if (self.indicatorLabel.hidden == NO) {
		[self positionIndicatorLabel];
	}
}

- (void)positionIndicatorLabel {
	MADLabelPageSlider *label = self.indicatorLabel;
	if (label == nil) return;
	CGSize size = [label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
	CGFloat labelWidth = MIN(ceil(size.width), MAX(0.0, self.bounds.size.width + 240.0));
	CGFloat labelHeight = ceil(size.height);
	CGRect thumbRect = [self.slider thumbRect];
	CGRect thumbInSelf = [self.slider convertRect:thumbRect toView:self];
	CGFloat x = CGRectGetMinX(thumbInSelf) - labelWidth - 10.0;
	CGFloat y = CGRectGetMidY(thumbInSelf) - labelHeight / 2.0;
	CGFloat maxVisibleY = MAX(0.0, self.bounds.size.height - labelHeight);
	y = MIN(MAX(y, 0.0), maxVisibleY);
	if (self.superview != nil) {
		CGFloat minimumXInSuperview = 8.0;
		if (self.frame.origin.x + x < minimumXInSuperview) {
			x = minimumXInSuperview - self.frame.origin.x;
		}
	} else if (x < 0.0) {
		x = 0.0;
	}
	label.frame = CGRectMake(round(x), round(y), labelWidth, labelHeight);
}

#pragma mark - Page state

- (NSUInteger)numberOfPages {
	return _numberOfPages;
}

- (void)setNumberOfPages:(NSUInteger)numberOfPages {
	if (![NSThread isMainThread]) {
		dispatch_async(dispatch_get_main_queue(), ^{ [self setNumberOfPages:numberOfPages]; });
		return;
	}
	_numberOfPages = numberOfPages;
	MADSliderPageVertical *slider = self.slider;
	float maximum = numberOfPages > 1 ? (float)(numberOfPages - 1) : 0.0f;
	NSUInteger currentIndex = [self.class pageIndexForSliderValue:slider.value
													numberOfPages:_numberOfPages > 0 ? _numberOfPages : 1];
	if (numberOfPages <= 1) {
		currentIndex = 0;
	}
	slider.minimumValue = 0.0f;
	slider.maximumValue = maximum;
	slider.value = (numberOfPages > 0) ? [self.class sliderValueForPageIndex:currentIndex
															   numberOfPages:numberOfPages] : 0.0f;
	self.deliveryGeneration += 1;
	self.pendingPageIndex = NSNotFound;
	self.deliveryScheduled = NO;
	self.hasDeliveredPage = NO;
	self.lastDeliveredPageIndex = NSNotFound;
	BOOL showsTrack = numberOfPages > 1;
	self.hidden = !showsTrack;
	self.accessibilityElementsHidden = !showsTrack;
	self.isAccessibilityElement = showsTrack;
	BOOL effectiveEnabled = showsTrack && self.requestedEnabled;
	self.userInteractionEnabled = effectiveEnabled;
	slider.enabled = effectiveEnabled;
	[self updateAccessibilityValue];
	if (!showsTrack) {
		[self hidePageIndicatorAnimated:NO];
	} else if (self.indicatorLabel.hidden == NO) {
		[self updateIndicatorForPageIndex:currentIndex];
	}
	[self setNeedsLayout];
}

- (BOOL)isEnabled {
	return self.requestedEnabled && _numberOfPages > 1;
}

- (void)setEnabled:(BOOL)enabled {
	if (![NSThread isMainThread]) {
		dispatch_async(dispatch_get_main_queue(), ^{ [self setEnabled:enabled]; });
		return;
	}
	self.requestedEnabled = enabled;
	BOOL effective = enabled && _numberOfPages > 1;
	self.userInteractionEnabled = effective;
	self.slider.enabled = effective;
	if (!effective) {
		[self.slider cancelTrackingInteraction];
	}
	[self updateAccessibilityValue];
	[self setNeedsDisplay];
}

- (NSUInteger)currentPageIndex {
	if (_numberOfPages == 0) return NSNotFound;
	return [self.class pageIndexForSliderValue:self.slider.value numberOfPages:_numberOfPages];
}

- (float)value {
	return self.slider.value;
}

- (void)setValue:(float)value {
	MADSliderPageVertical *slider = self.slider;
	slider.value = value;
	[self syncStateToProgrammaticValue];
}

- (float)minimumValue {
	return self.slider.minimumValue;
}

- (float)maximumValue {
	return self.slider.maximumValue;
}

- (void)setCurrentPageIndex:(NSUInteger)pageIndex animated:(BOOL)animated {
	(void)animated;
	if (_numberOfPages == 0) return;
	NSUInteger clamped = MIN(pageIndex, _numberOfPages - 1);
	float newValue = [self.class sliderValueForPageIndex:clamped numberOfPages:_numberOfPages];
	MADSliderPageVertical *slider = self.slider;
	if (slider.value != newValue) {
		slider.value = newValue;
	}
	[self syncStateToProgrammaticValue];
}

- (void)syncStateToProgrammaticValue {
	if (_numberOfPages == 0) return;
	NSUInteger index = [self.class pageIndexForSliderValue:self.slider.value numberOfPages:_numberOfPages];
	self.deliveryGeneration += 1;
	self.pendingPageIndex = NSNotFound;
	self.deliveryScheduled = NO;
	self.lastDeliveredPageIndex = index;
	self.hasDeliveredPage = YES;
	[self updateAccessibilityValue];
	if (self.indicatorLabel.hidden == NO) {
		[self updateIndicatorForPageIndex:index];
	}
}

#pragma mark - Scrubbing and paced delegate delivery

/// Called on every touch change; the indicator follows the finger immediately
/// while the delegate receives display-paced latest-page deliveries.
- (void)handleSliderValueChanged:(MADSliderPageVertical *)sender {
	if (_numberOfPages < 2) return;
	NSUInteger index = [self.class pageIndexForSliderValue:sender.value numberOfPages:_numberOfPages];
	if (index == NSNotFound) return;
	self.scrubbing = sender.trackingTouch;
	[self updateIndicatorForPageIndex:index];
	[self showPageIndicator];
	[self requestPageIndex:index final:NO];
}

- (void)handleSliderDragEnded:(MADSliderPageVertical *)sender {
	if (_numberOfPages < 2) return;
	NSUInteger index = [self.class pageIndexForSliderValue:sender.value numberOfPages:_numberOfPages];
	if (index == NSNotFound) return;
	float snapped = [self.class sliderValueForPageIndex:index numberOfPages:_numberOfPages];
	if (sender.value != snapped) {
		sender.value = snapped;
	}
	self.scrubbing = NO;
	[self updateIndicatorForPageIndex:index];
	[self requestPageIndex:index final:YES];
	[self scheduleIndicatorHide];
}

- (void)handleSliderDragCancelled:(MADSliderPageVertical *)sender {
	if (_numberOfPages < 2) return;
	// An interrupted gesture keeps the exact page the user reached, snapped to a
	// whole page, and delivers it as the terminal state.
	NSUInteger index = [self.class pageIndexForSliderValue:sender.value numberOfPages:_numberOfPages];
	if (index == NSNotFound) return;
	float snapped = [self.class sliderValueForPageIndex:index numberOfPages:_numberOfPages];
	if (sender.value != snapped) {
		sender.value = snapped;
	}
	self.scrubbing = NO;
	[self updateIndicatorForPageIndex:index];
	[self requestPageIndex:index final:YES];
	[self scheduleIndicatorHide];
}

- (void)requestPageIndex:(NSUInteger)index final:(BOOL)isFinal {
	if (_numberOfPages == 0 || index == NSNotFound) return;
	if (isFinal) {
		self.deliveryGeneration += 1;
		self.pendingPageIndex = NSNotFound;
		self.deliveryScheduled = NO;
		[self deliverPageIndexIfNeeded:index];
		return;
	}
	if (self.deliveryScheduled && self.pendingPageIndex == index) return;
	self.pendingPageIndex = index;
	if (self.deliveryScheduled) return;
	self.deliveryScheduled = YES;
	uint64_t token = ++self.deliveryGeneration;
	NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
	NSTimeInterval delay = 0.0;
	if (self.hasDeliveredPage) {
		NSTimeInterval elapsed = now - self.lastDeliveryUptime;
		if (elapsed < MADSliderDeliveryMinimumInterval) {
			delay = MADSliderDeliveryMinimumInterval - elapsed;
		}
	}
	__weak MADPageSlider *weakSelf = self;
	dispatch_block_t deliver = ^{
		MADPageSlider *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		if (token != strongSelf.deliveryGeneration || strongSelf.deliveryScheduled == NO) return;
		strongSelf.deliveryScheduled = NO;
		NSUInteger latest = strongSelf.pendingPageIndex;
		strongSelf.pendingPageIndex = NSNotFound;
		if (latest == NSNotFound) return;
		[strongSelf deliverPageIndexIfNeeded:latest];
	};
	if (delay > 0.0) {
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
					   dispatch_get_main_queue(), deliver);
	} else {
		dispatch_async(dispatch_get_main_queue(), deliver);
	}
}

- (void)deliverPageIndexIfNeeded:(NSUInteger)index {
	if (_numberOfPages == 0 || index == NSNotFound) return;
	NSUInteger clamped = MIN(index, _numberOfPages - 1);
	if (self.hasDeliveredPage && clamped == self.lastDeliveredPageIndex) {
		return;
	}
	self.lastDeliveredPageIndex = clamped;
	self.hasDeliveredPage = YES;
	self.lastDeliveryUptime = [NSProcessInfo processInfo].systemUptime;
	id<MADPageSliderProtocol> delegate = self.sliderDelegate;
	if ([delegate respondsToSelector:@selector(sliderDidChangeToPage:)]) {
		[delegate sliderDidChangeToPage:clamped];
	}
}

#pragma mark - Indicator

- (BOOL)isPageIndicatorVisible {
	return self.indicatorLabel != nil && self.indicatorLabel.hidden == NO &&
		self.indicatorLabel.alpha > 0.01;
}

- (void)updateIndicatorForPageIndex:(NSUInteger)index {
	if (_numberOfPages == 0) return;
	MADLabelPageSlider *label = self.indicatorLabel;
	if (label == nil) return;
	[label configureForPageIndex:index numberOfPages:_numberOfPages locale:nil];
	[self positionIndicatorLabel];
}

- (void)showPageIndicator {
	if (_numberOfPages < 2) return;
	[self.indicatorHideTimer invalidate];
	self.indicatorHideTimer = nil;
	MADLabelPageSlider *label = self.indicatorLabel;
	if (label == nil) return;
	[label.layer removeAllAnimations];
	label.hidden = NO;
	label.alpha = 1.0;
	[self positionIndicatorLabel];
}

- (void)scheduleIndicatorHide {
	if (self.indicatorLabel.hidden) return;
	[self.indicatorHideTimer invalidate];
	__weak MADPageSlider *weakSelf = self;
	self.indicatorHideTimer = [NSTimer scheduledTimerWithTimeInterval:MADSliderIndicatorHideDelay
															  repeats:NO
																block:^(NSTimer * __unused timer) {
		MADPageSlider *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		strongSelf.indicatorHideTimer = nil;
		if (strongSelf.scrubbing) return;
		[strongSelf hidePageIndicatorAnimated:YES];
	}];
}

- (void)hidePageIndicatorAnimated:(BOOL)animated {
	[self.indicatorHideTimer invalidate];
	self.indicatorHideTimer = nil;
	MADLabelPageSlider *label = self.indicatorLabel;
	if (label == nil || label.hidden) return;
	[label.layer removeAllAnimations];
	if (!animated || self.window == nil) {
		label.alpha = 0.0;
		label.hidden = YES;
		return;
	}
	__weak MADPageSlider *weakSelf = self;
	[UIView animateWithDuration:0.25 animations:^{
		MADPageSlider *strongSelf = weakSelf;
		strongSelf.indicatorLabel.alpha = 0.0;
	} completion:^(BOOL finished) {
		MADPageSlider *strongSelf = weakSelf;
		if (strongSelf == nil || strongSelf.scrubbing) return;
		if (finished || strongSelf.indicatorLabel.alpha <= 0.01) {
			strongSelf.indicatorLabel.hidden = YES;
		}
	}];
}

#pragma mark - Accessibility

- (void)updateAccessibilityValue {
	if (_numberOfPages == 0) {
		self.accessibilityValue = NSLocalizedString(@"Nothing to display.",
			@"Accessibility value for the page scrubber when the report has no pages.");
	} else {
		self.accessibilityValue = [self.class indicatorTextForPageIndex:[self currentPageIndex]
														 numberOfPages:_numberOfPages
																locale:nil];
	}
	if (self.requestedEnabled && _numberOfPages > 1) {
		self.accessibilityTraits = UIAccessibilityTraitAdjustable;
	} else {
		self.accessibilityTraits = UIAccessibilityTraitAdjustable | UIAccessibilityTraitNotEnabled;
	}
}

- (void)adjustPageByDelta:(NSInteger)delta {
	if (_numberOfPages < 2) return;
	NSUInteger current = [self currentPageIndex];
	if (current == NSNotFound) current = 0;
	NSInteger target = (NSInteger)current + delta;
	if (target < 0) target = 0;
	if ((NSUInteger)target >= _numberOfPages) target = (NSInteger)_numberOfPages - 1;
	NSUInteger index = (NSUInteger)target;
	float newValue = [self.class sliderValueForPageIndex:index numberOfPages:_numberOfPages];
	self.slider.value = newValue;
	[self updateIndicatorForPageIndex:index];
	[self showPageIndicator];
	[self requestPageIndex:index final:YES];
	[self scheduleIndicatorHide];
	[self updateAccessibilityValue];
	UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, self.accessibilityValue);
}

- (void)accessibilityIncrement {
	[self adjustPageByDelta:1];
}

- (void)accessibilityDecrement {
	[self adjustPageByDelta:-1];
}

- (BOOL)accessibilityActivate {
	if (_numberOfPages < 2) return NO;
	return YES;
}

#pragma mark - Window lifecycle

- (void)didMoveToWindow {
	[super didMoveToWindow];
	if (self.window == nil) {
		[self.slider cancelTrackingInteraction];
		self.scrubbing = NO;
		[self hidePageIndicatorAnimated:NO];
	} else {
		[self setNeedsLayout];
	}
}

#pragma mark - Debugging

- (NSString *)debugDescription {
	if (![NSThread isMainThread]) {
		__block NSString *descriptionOnMain;
		dispatch_sync(dispatch_get_main_queue(), ^{
			descriptionOnMain = [self debugDescription];
		});
		return descriptionOnMain;
	}
	NSString *sliderState = [NSString stringWithFormat:@"enabled: %@, value: %.2f, pages: %lu, scrubbing: %@",
							 self.isEnabled ? @"YES" : @"NO", self.value, (unsigned long)self.numberOfPages,
							 self.scrubbing ? @"YES" : @"NO"];
	return [NSString stringWithFormat:@"<%@: %p> frame: %@; state: {%@}",
			NSStringFromClass([self class]), self, NSStringFromCGRect(self.frame), sliderState];
}

@end
