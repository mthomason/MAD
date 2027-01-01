//
//  MADReportPageViewProtocol.h
//  MAD Designer
//
//  Created by Michael on 2/9/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADReportPageViewProtocol_h
#define MADReportPageViewProtocol_h

#import <MAD/MADPrintPageRenderer.h>

@class MADReportPageView, MADVisiblePageAggregateScheduler;

@protocol MADReportPageViewProtocol <NSObject>
  @required
	- (NSUInteger)pageNumber;
	- (NSDate * _Nullable)lastCacheDate;
	- (MADPrintPageRenderer * _Nullable)printPageRenderer;
	- (NSURL * _Nonnull)thumbnailURL;
	- (NSURL * _Nonnull)documentURL;
  @optional
	/// Visible-page aggregate scheduler of the document this page belongs to;
	/// nil when the Viewer has none.
	- (nullable MADVisiblePageAggregateScheduler *)visiblePageAggregateScheduler;
	- (NSUInteger)numberOfPages;
	/// Monotonic revision of the document content/identity; a thumbnail writer
	/// captures it before rendering and discards a stale completion.
	- (NSUInteger)thumbnailRevision;
	- (void)reportPageView:(MADReportPageView * _Nonnull)pageView
	  didFailToRenderPage:(NSUInteger)pageNumber
					error:(NSError * _Nonnull)error;
@end

#endif /* MADReportPageViewProtocol_h */
