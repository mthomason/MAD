//
//  MADActivityIndicatorLabel.m
//  MAD
//
//  Created by Michael on 1/15/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import "MADActivityIndicatorLabel.h"

@implementation MADActivityIndicatorLabel

- (instancetype)initWithFrame:(CGRect)frame {
	if (self = [super initWithFrame: frame]) {
		self.font = [UIFont fontWithName: @"Helvetica-Light" size: 11.0000f];
		self.textColor = [UIColor lightTextColor];
		self.text = NSLocalizedString(@"Formatting report.", @"Formatting report.");
		self.autoresizingMask = UIViewAutoresizingFlexibleBottomMargin |
								UIViewAutoresizingFlexibleWidth;
		self.textAlignment = NSTextAlignmentCenter;
	}
	return self;
}

@end
#endif
