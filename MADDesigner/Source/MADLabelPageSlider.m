//
//  MADLabelPageSlider.m
//  MAD Designer
//
//  Created by Michael on 8/21/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADLabelPageSlider.h"
#import <UIKit/UIColor.h>
#import <UIKit/UIFont.h>
#import <UIKit/UIFontDescriptor.h>
#import <UIKit/UIFontMetrics.h>
#import <UIKit/UIAccessibility.h>
#import <UIKit/NSParagraphStyle.h>
#import <UIKit/NSAttributedString.h>

static const CGFloat MADPageIndicatorHorizontalPadding = 12.0;
static const CGFloat MADPageIndicatorVerticalPadding = 7.0;

@implementation MADLabelPageSlider

- (instancetype)initWithFrame:(CGRect)frame {
	if (self = [super initWithFrame:frame]) {
		self.backgroundColor = UIColor.secondarySystemBackgroundColor;
		self.textColor = UIColor.labelColor;
		self.textAlignment = NSTextAlignmentCenter;
		UIFont *base = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightMedium];
		self.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:base];
		self.adjustsFontForContentSizeCategory = YES;
		self.numberOfLines = 1;
		self.lineBreakMode = NSLineBreakByTruncatingMiddle;
		self.userInteractionEnabled = NO;
		self.isAccessibilityElement = NO;
		self.layer.cornerRadius = 11.0;
		self.layer.borderWidth = 0.5;
		self.layer.masksToBounds = YES;
		[self updateBorderColor];
	}
	return self;
}

- (void)traitCollectionDidChange:(nullable UITraitCollection *)previousTraitCollection {
	[super traitCollectionDidChange:previousTraitCollection];
	[self updateBorderColor];
	[self setNeedsLayout];
}

- (void)updateBorderColor {
	self.layer.borderColor = UIColor.separatorColor.CGColor;
}

- (void)setPageNumber:(NSUInteger)pageNumber {
	_pageNumber = pageNumber;
	if (pageNumber > 0) {
		NSString *grouped = [NSNumberFormatter localizedStringFromNumber:@(pageNumber)
															numberStyle:NSNumberFormatterDecimalStyle];
		self.text = [NSString localizedStringWithFormat:NSLocalizedString(@"Page %@", @"Transient floating page indicator when the total page count is not shown."), grouped];
	}
}

+ (NSString *)textForPageIndex:(NSUInteger)pageIndex
				 numberOfPages:(NSUInteger)numberOfPages
						locale:(nullable NSLocale *)locale {
	if (numberOfPages == 0) {
		return NSLocalizedString(@"Nothing to display.",
			@"Transient page indicator when the report has no pages.");
	}
	NSUInteger clampedIndex = MIN(pageIndex, numberOfPages - 1);
	NSLocale *effectiveLocale = locale ?: NSLocale.currentLocale;
	NSNumberFormatter *formatter = [[NSNumberFormatter alloc] init];
	formatter.locale = effectiveLocale;
	formatter.numberStyle = NSNumberFormatterDecimalStyle;
	NSString *page = [formatter stringFromNumber:@((long long)clampedIndex + 1)] ?: @"1";
	NSString *total = [formatter stringFromNumber:@((long long)numberOfPages)] ?: @"1";
	NSString *format = NSLocalizedString(@"Page %1$@ of %2$@",
		@"Transient floating page indicator: %1$@ is the current grouped page number; %2$@ is the grouped total page count.");
	return [NSString localizedStringWithFormat:format, page, total];
}

- (void)configureForPageIndex:(NSUInteger)pageIndex
				numberOfPages:(NSUInteger)numberOfPages
					   locale:(nullable NSLocale *)locale {
	self.pageNumber = numberOfPages > 0 ? MIN(pageIndex, numberOfPages - 1) + 1 : 0;
	self.text = [self.class textForPageIndex:pageIndex numberOfPages:numberOfPages locale:locale];
	[self setNeedsLayout];
}

- (void)drawTextInRect:(CGRect)rect {
	UIEdgeInsets insets = UIEdgeInsetsMake(MADPageIndicatorVerticalPadding,
										   MADPageIndicatorHorizontalPadding,
										   MADPageIndicatorVerticalPadding,
										   MADPageIndicatorHorizontalPadding);
	[super drawTextInRect:UIEdgeInsetsInsetRect(rect, insets)];
}

- (CGSize)sizeThatFits:(CGSize)size {
	CGSize textSize = [super sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
	(void)size;
	return CGSizeMake(ceil(textSize.width) + MADPageIndicatorHorizontalPadding * 2.0,
					  ceil(textSize.height) + MADPageIndicatorVerticalPadding * 2.0);
}

- (CGSize)intrinsicContentSize {
	return [self sizeThatFits:CGSizeZero];
}

@end
