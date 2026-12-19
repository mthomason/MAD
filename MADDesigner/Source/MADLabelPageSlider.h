//
//  MADLabelPageSlider.h
//  MAD Designer
//
//  Created by Michael on 8/21/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_Designer_MADLabelPageSlider_h
#define MAD_Designer_MADLabelPageSlider_h

#import <UIKit/UILabel.h>

NS_ASSUME_NONNULL_BEGIN

/// The transient floating page indicator shown while scrubbing the Viewer's
/// right-edge track.  It replaces the old permanent column of 9-point labels.
@interface MADLabelPageSlider : UILabel

/// One-based page number currently displayed (0 when no pages exist).
@property (nonatomic, assign) NSUInteger pageNumber;

- (void)configureForPageIndex:(NSUInteger)pageIndex
				numberOfPages:(NSUInteger)numberOfPages
					   locale:(nullable NSLocale *)locale;

/// Localized, grouped "Page X of Y" text for a zero-based page index.
+ (NSString *)textForPageIndex:(NSUInteger)pageIndex
				 numberOfPages:(NSUInteger)numberOfPages
						locale:(nullable NSLocale *)locale;

@end

NS_ASSUME_NONNULL_END

#endif
