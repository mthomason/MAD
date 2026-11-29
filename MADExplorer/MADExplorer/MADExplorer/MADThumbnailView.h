//
//  MADThumbnailView.h
//  MADExplorer
//
//  Created by Michael Thomason on 6/23/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MADThumbnailView_h
#define Reports_MADThumbnailView_h

#import <UIKit/UIImageView.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADThumbnailView : UIImageView

/// The thumbnail to display.  `nil` shows the blank placeholder image.
@property (nonatomic, copy, nullable) NSURL *thumbnailURL;
- (void)prepareForReuse;

@end

NS_ASSUME_NONNULL_END

#endif
