//
//  MADPageSlider.h
//  MAD Designer
//
//  Created by Michael Thomason on 2/21/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_Designer_MADPageSlider_h
#define MAD_Designer_MADPageSlider_h

#import <UIKit/UIView.h>

NS_ASSUME_NONNULL_BEGIN

@protocol MADPageSliderProtocol <NSObject>
- (void)sliderDidChangeToPage:(NSUInteger)page;
@end

@class MADSliderPageVertical;

/// Right-edge vertical proportional page scrubber for the report Viewer.
/// Keeps the track unobtrusive, shows a transient localized page indicator while
/// scrubbing, delivers live page changes at display pace, and preserves the exact
/// released page.
@interface MADPageSlider : UIView

@property (nonatomic) NSUInteger numberOfPages;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (nonatomic, weak) id <MADPageSliderProtocol> sliderDelegate;
@property (readonly, strong, getter=pageSlider) MADSliderPageVertical *slider;

/// Zero-based current page index represented by the track (NSNotFound with no pages).
@property (readonly, nonatomic) NSUInteger currentPageIndex;
@property (readonly, nonatomic, getter=isScrubbing) BOOL scrubbing;
@property (readonly, nonatomic, getter=isPageIndicatorVisible) BOOL pageIndicatorVisible;

@property (nonatomic) float value;
@property (readonly, nonatomic) float minimumValue;
@property (readonly, nonatomic) float maximumValue;

- (void)setCurrentPageIndex:(NSUInteger)pageIndex animated:(BOOL)animated;
- (void)hidePageIndicatorAnimated:(BOOL)animated;

/// Deterministic conversion helpers (values are zero-based page indices).
+ (NSUInteger)pageIndexForSliderValue:(float)value numberOfPages:(NSUInteger)numberOfPages;
+ (float)sliderValueForPageIndex:(NSUInteger)pageIndex numberOfPages:(NSUInteger)numberOfPages;
+ (NSString *)indicatorTextForPageIndex:(NSUInteger)pageIndex
						  numberOfPages:(NSUInteger)numberOfPages
								 locale:(nullable NSLocale *)locale;

@end

NS_ASSUME_NONNULL_END

#endif
