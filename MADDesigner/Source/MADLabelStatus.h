//
//  MADLabelStatus.h
//  MAD Designer
//
//  Created by Michael Thomason on 10/28/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_Designer_MADLabelStatus_h
#define MAD_Designer_MADLabelStatus_h

#import <UIKit/UILabel.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADLabelStatus : UILabel

	- (void)updateRecordsReadStatusWithNumberOfPagesFormatted:(NSNumber *)numberOfRecs;
	- (void)updateRecordsReadStatusWithNumberOfRecordsRead:(NSNumber *)numberOfRecs;
	/// The refresh phase, from the moment the run starts.
	- (void)updateRefreshStarted;
	/// The formatting phase, before the first page number is known.
	- (void)updateFormattingStarted;

	- (void)updatePageStatus:(MADReportPosition)reportPosition;
	- (void)updateStatusWithTime:(NSString *)timeMessage;
	- (void)updateStatusWithRecordsRead:(NSString *)message;
	- (void)updateStatusWithPageNumber:(NSString *)message;
	- (void)displayNoCache;

	/// Replaces the status with a concise error message.  The technical detail is
	/// exposed as the accessibility value so the visible line stays short.  Normal
	/// progress updates are ignored until -clearErrorStatus is called.
	- (void)displayErrorStatus:(NSString *)message detail:(nullable NSString *)detail;
	- (void)clearErrorStatus;
	@property (nonatomic, readonly, getter=isDisplayingErrorStatus) BOOL displayingErrorStatus;

@end

NS_ASSUME_NONNULL_END

#endif
