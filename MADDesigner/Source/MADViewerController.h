//
//  MADViewerController.h
//  Reports
//
//  Created by Michael Thomason on 7/20/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MADViewerController_h
#define Reports_MADViewerController_h

#import "MADViewControllerDocumentProtocol.h"
#import "MADTabBarItemProtocol.h"
#import "MADOperationRefreshReload.h"
#import "MADOperationRefreshReloadProtocol.h"

#import <MAD/MADActivityProtocol.h>
#import <MAD/MADPaperType.h>

#import <UIKit/UIPageViewController.h>

@protocol MADViewControllerStandardProtocol;

NS_ASSUME_NONNULL_BEGIN

@interface MADViewerController : UIPageViewController <MADViewControllerDocumentProtocol, MADTabBarImageProtocol, MADOperationRefreshReloadProtocol>

@property (nonatomic, weak, nullable) id <MADViewControllerStandardProtocol> viewControllerDelegate;
@property (nonatomic, assign) MTPaperType selectedPaperType;
@property (nonatomic, assign, readonly) MTPaperType renderedPaperType;

+ (instancetype)newViewerController:(MADocument *)document;

+ (BOOL)isRefreshCancellationError:(nullable NSError *)error;
+ (NSString *)errorDetailForError:(nullable NSError *)error fallback:(nullable NSString *)fallback;
+ (NSString *)formattedRefreshDate:(nullable NSDate *)date locale:(nullable NSLocale *)locale;
+ (NSString *)refreshFailureStatusForPreviousResult:(BOOL)hasPreviousResult
								previousRefreshDate:(nullable NSDate *)previousRefreshDate
											locale:(nullable NSLocale *)locale;
+ (NSString *)refreshCancellationStatusForPreviousResult:(BOOL)hasPreviousResult
									 previousRefreshDate:(nullable NSDate *)previousRefreshDate
												 locale:(nullable NSLocale *)locale;
+ (NSString *)renderFailureStatusMessage;

- (void)selectPaperType:(MTPaperType)paperType;
- (IBAction)refresh:(nullable id)sender;
- (IBAction)zoomToActualSize:(nullable id)sender;
- (IBAction)zoomToFit:(nullable id)sender;
- (IBAction)zoomToFullScreen:(nullable id)sender;

@end

NS_ASSUME_NONNULL_END

#endif
