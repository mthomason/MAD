//
//  MTSliderPageVertical.h
//  MAD
//
//  Created by Michael Thomason on 5/13/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MTSliderPageVertical_h
#define MAD_MTSliderPageVertical_h

#import <UIKit/UIControl.h>

NS_ASSUME_NONNULL_BEGIN

/// Vertical proportional page track for the Viewer's right-edge scrubber.
/// Top is the first page; bottom is the last.  The control owns touch tracking so
/// it can keep one narrow 44-point column touchable without a rotated UISlider.
@interface MADSliderPageVertical : UIControl

@property (nonatomic) float minimumValue;
@property (nonatomic) float maximumValue;
@property (nonatomic) float value;
@property (nonatomic, getter=isContinuous) BOOL continuous;
@property (nonatomic, readonly, getter=isTrackingTouch) BOOL trackingTouch;

/// Geometry for a value.  Exposed for the floating indicator and deterministic tests.
- (CGRect)trackRect;
- (CGRect)thumbRect;
- (float)valueForPointInBounds:(CGPoint)point;

- (void)setValue:(float)value animated:(BOOL)animated;
- (void)cancelTrackingInteraction;

@end

NS_ASSUME_NONNULL_END

#endif
