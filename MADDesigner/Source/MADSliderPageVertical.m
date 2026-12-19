//
//  MTSliderPageVertical.m
//  MAD
//
//  Created by Michael Thomason on 5/13/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADSliderPageVertical.h"
#import <UIKit/UIColor.h>
#import <UIKit/UIEvent.h>
#import <UIKit/UITouch.h>
#import <UIKit/UIScreen.h>
#import <UIKit/UIKitDefines.h>
#import <UIKit/UIGraphics.h>
#import <UIKit/UIBezierPath.h>
#import <UIKit/UIAccessibility.h>
#import <UIKit/NSAttributedString.h>
#import <UIKit/NSStringDrawing.h>

static const CGFloat MADVerticalTrackWidth = 4.0;
static const CGFloat MADVerticalThumbDiameter = 22.0;
static const CGFloat MADVerticalThumbInset = 4.0;

@interface MADSliderPageVertical ()
@property (nonatomic, assign) BOOL trackingTouch;
@property (nonatomic, assign) float valueBeforeTracking;
@end

@implementation MADSliderPageVertical

- (instancetype)initWithFrame:(CGRect)frame {
	if (self = [super initWithFrame:frame]) {
		_minimumValue = 0.0f;
		_maximumValue = 0.0f;
		_value = 0.0f;
		_continuous = YES;
		_trackingTouch = NO;
		self.backgroundColor = [UIColor clearColor];
		self.opaque = NO;
		self.contentMode = UIViewContentModeRedraw;
		self.isAccessibilityElement = NO;
		self.multipleTouchEnabled = NO;
	}
	return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
	if (self = [super initWithCoder:coder]) {
		_minimumValue = 0.0f;
		_maximumValue = 0.0f;
		_value = 0.0f;
		_continuous = YES;
		self.backgroundColor = [UIColor clearColor];
		self.opaque = NO;
		self.contentMode = UIViewContentModeRedraw;
		self.isAccessibilityElement = NO;
		self.multipleTouchEnabled = NO;
	}
	return self;
}

- (void)setMinimumValue:(float)minimumValue {
	if (_minimumValue == minimumValue) return;
	_minimumValue = minimumValue;
	if (_maximumValue < _minimumValue) _maximumValue = _minimumValue;
	_value = MIN(MAX(_value, _minimumValue), _maximumValue);
	[self setNeedsDisplay];
}

- (void)setMaximumValue:(float)maximumValue {
	if (_maximumValue == maximumValue) return;
	_maximumValue = maximumValue;
	if (_maximumValue < _minimumValue) _minimumValue = _maximumValue;
	_value = MIN(MAX(_value, _minimumValue), _maximumValue);
	[self setNeedsDisplay];
}

- (void)setValue:(float)value {
	[self setValue:value animated:NO];
}

- (void)setValue:(float)value animated:(BOOL)animated {
	(void)animated;
	if (isnan(value)) value = _minimumValue;
	value = MIN(MAX(value, _minimumValue), _maximumValue);
	if (_value == value) return;
	_value = value;
	[self setNeedsDisplay];
}

- (void)setEnabled:(BOOL)enabled {
	[super setEnabled:enabled];
	if (!enabled && self.trackingTouch) {
		[self cancelTrackingInteraction];
	}
	[self setNeedsDisplay];
}

- (void)setHighlighted:(BOOL)highlighted {
	[super setHighlighted:highlighted];
	[self setNeedsDisplay];
}

- (void)traitCollectionDidChange:(nullable UITraitCollection *)previousTraitCollection {
	[super traitCollectionDidChange:previousTraitCollection];
	[self setNeedsDisplay];
}

#pragma mark - Geometry

- (CGRect)trackRect {
	CGFloat radius = MADVerticalThumbDiameter / 2.0;
	CGFloat pad = radius + MADVerticalThumbInset;
	CGFloat top = pad;
	CGFloat bottom = self.bounds.size.height - pad;
	if (bottom < top) {
		top = bottom = self.bounds.size.height / 2.0;
	}
	return CGRectMake(CGRectGetMidX(self.bounds) - MADVerticalTrackWidth / 2.0,
					  top,
					  MADVerticalTrackWidth,
					  MAX(0.0, bottom - top));
}

- (CGRect)thumbRect {
	CGRect track = [self trackRect];
	CGFloat range = _maximumValue - _minimumValue;
	float fraction = range > 0.0f ? (_value - _minimumValue) / range : 0.0f;
	fraction = MIN(MAX(fraction, 0.0f), 1.0f);
	CGFloat centerY = track.origin.y + fraction * track.size.height;
	CGFloat radius = MADVerticalThumbDiameter / 2.0;
	return CGRectMake(CGRectGetMidX(self.bounds) - radius, centerY - radius,
					  MADVerticalThumbDiameter, MADVerticalThumbDiameter);
}

- (float)valueForPointInBounds:(CGPoint)point {
	CGRect track = [self trackRect];
	CGFloat range = _maximumValue - _minimumValue;
	if (range <= 0.0f) return _minimumValue;
	CGFloat fraction = 0.0;
	if (track.size.height > 0.0) {
		fraction = (point.y - track.origin.y) / track.size.height;
	} else if (track.size.height == 0.0) {
		fraction = 0.0;
	}
	fraction = MIN(MAX(fraction, 0.0), 1.0);
	return (float)(_minimumValue + fraction * range);
}

#pragma mark - Drawing

- (void)drawRect:(CGRect)rect {
	(void)rect;
	if (self.bounds.size.width <= 0.0 || self.bounds.size.height <= 0.0) return;
	CGContextRef context = UIGraphicsGetCurrentContext();
	if (context == NULL) return;
	BOOL enabled = self.enabled;
	UIColor *trackColor = enabled
		? [UIColor.separatorColor colorWithAlphaComponent:0.55]
		: [UIColor.separatorColor colorWithAlphaComponent:0.25];
	UIColor *thumbColor = enabled
		? UIColor.systemBlueColor
		: UIColor.systemGray2Color;

	CGRect track = [self trackRect];
	UIBezierPath *trackPath = [UIBezierPath bezierPathWithRoundedRect:track
														cornerRadius:MADVerticalTrackWidth / 2.0];
	[trackColor setFill];
	[trackPath fill];

	CGRect thumb = [self thumbRect];
	if (self.highlighted) {
		UIColor *halo = [thumbColor colorWithAlphaComponent:0.22];
		[halo setFill];
		[[UIBezierPath bezierPathWithOvalInRect:CGRectInset(thumb, -5.0, -5.0)] fill];
	}
	CGContextSaveGState(context);
	CGContextSetShadowWithColor(context, CGSizeMake(0.0, 1.0), 2.0,
								[UIColor.blackColor colorWithAlphaComponent:0.22].CGColor);
	[thumbColor setFill];
	[[UIBezierPath bezierPathWithOvalInRect:thumb] fill];
	CGContextRestoreGState(context);
}

#pragma mark - Touch tracking

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(nullable UIEvent *)event {
	(void)event;
	if (!self.enabled || _maximumValue <= _minimumValue) return NO;
	self.trackingTouch = YES;
	self.valueBeforeTracking = _value;
	self.highlighted = YES;
	CGPoint point = [touch locationInView:self];
	float newValue = [self valueForPointInBounds:point];
	if (newValue != _value) {
		_value = MIN(MAX(newValue, _minimumValue), _maximumValue);
		[self setNeedsDisplay];
	}
	if (self.continuous) {
		[self sendActionsForControlEvents:UIControlEventValueChanged];
	}
	return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(nullable UIEvent *)event {
	(void)event;
	if (!self.trackingTouch || !self.enabled) return NO;
	CGPoint point = [touch locationInView:self];
	float newValue = [self valueForPointInBounds:point];
	newValue = MIN(MAX(newValue, _minimumValue), _maximumValue);
	if (newValue != _value) {
		_value = newValue;
		[self setNeedsDisplay];
		if (self.continuous) {
			[self sendActionsForControlEvents:UIControlEventValueChanged];
		}
	}
	return YES;
}

- (void)endTrackingWithTouch:(nullable UITouch *)touch withEvent:(nullable UIEvent *)event {
	(void)event;
	if (!self.trackingTouch) return;
	if (touch != nil && self.enabled) {
		CGPoint point = [touch locationInView:self];
		float finalValue = MIN(MAX([self valueForPointInBounds:point], _minimumValue), _maximumValue);
		if (finalValue != _value) {
			_value = finalValue;
			[self setNeedsDisplay];
		}
	}
	self.trackingTouch = NO;
	self.highlighted = NO;
	BOOL inside = touch != nil ? CGRectContainsPoint(self.bounds, [touch locationInView:self]) : YES;
	[self sendActionsForControlEvents:inside ? UIControlEventTouchUpInside : UIControlEventTouchUpOutside];
}

- (void)cancelTrackingWithEvent:(nullable UIEvent *)event {
	(void)event;
	if (!self.trackingTouch) return;
	self.trackingTouch = NO;
	self.highlighted = NO;
	[self sendActionsForControlEvents:UIControlEventTouchCancel];
}

- (void)cancelTrackingInteraction {
	if (!self.trackingTouch) return;
	self.trackingTouch = NO;
	self.highlighted = NO;
	[self sendActionsForControlEvents:UIControlEventTouchCancel];
}

- (BOOL)pointInside:(CGPoint)point withEvent:(nullable UIEvent *)event {
	if (!self.enabled || self.hidden) return NO;
	return CGRectContainsPoint(self.bounds, point);
}

@end
