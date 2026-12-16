//
//  MADLabelStatus.m
//  MAD Designer
//
//  Created by Michael Thomason on 10/28/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADLabelStatus.h"
#import <UIKit/NSAttributedString.h>
#import <UIKit/UIAccessibility.h>
#import <UIKit/NSLayoutAnchor.h>
#import <UIKit/NSLayoutConstraint.h>
#import <MADFoundation/madlog.h>

static NSString * const MADTextReadRecords      = @"\nRead %lld records.";
static NSString * const MADTextRefreshing       = @"\nRefreshing…";
static NSString * const MADTextFormatting       = @"\nFormatting…";
static NSString * const MADTextFormattingPage   = @"\nFormatting page %@.";
static NSString * const MADTextPageXofY         = @"\nPage %1$lld of %2$lld pages.";
static NSString * const MADTextNothingToDisplay = @"\nNothing to display.";
static NSString * const MADTextNoCache          = @"No Cache";
static const CGFloat ToolbarFontPointSize       = 8.0;

// Main-thread callers update the label immediately instead of waiting for a
// main-queue hop; background callers still marshal to the main queue.
static void MADLabelStatusRunOnMain(dispatch_block_t block) {
	if ([NSThread isMainThread]) {
		block();
	} else {
		dispatch_async(dispatch_get_main_queue(), block);
	}
}

@interface MADLabelStatus ()

	@property (nonatomic, strong) NSMutableAttributedString *statusMessage1;
	@property (nonatomic, strong) NSMutableAttributedString *statusMessage2;
	@property (nonatomic, strong) NSMutableAttributedString *statusMessage3;
	@property (nonatomic, strong) NSMutableAttributedString *display;
	@property (nonatomic, strong) NSDictionary *boldAttributes;
	@property (nonatomic, strong) NSDictionary *lightAttributes;
	@property (nonatomic, strong) NSDictionary *errorAttributes;
	@property (nonatomic, strong) NSDictionary *paragraphAttributes;

@end

@implementation MADLabelStatus {
	BOOL _displayingErrorStatus;
}

- (instancetype)initWithFrame:(CGRect)frame {
	if (self = [super initWithFrame:frame]) {
		[self configureInitialState];
	}
	return self;
}

- (void)configureInitialState {
	self.numberOfLines = 3;
	self.autoresizingMask = UIViewAutoresizingFlexibleWidth |
							UIViewAutoresizingFlexibleLeftMargin |
							UIViewAutoresizingFlexibleRightMargin;
	[self.widthAnchor constraintEqualToConstant:230.0].active = YES;
	[self.heightAnchor constraintEqualToConstant:44.0].active = YES;
	
	// Pre-allocate attributes
	_boldAttributes = @{
		NSForegroundColorAttributeName: [UIColor labelColor],
		NSFontAttributeName: [UIFont boldSystemFontOfSize:ToolbarFontPointSize]
	};
	
	_lightAttributes = @{
		NSForegroundColorAttributeName: [UIColor secondaryLabelColor],
		NSFontAttributeName: [UIFont systemFontOfSize:ToolbarFontPointSize]
	};

	_errorAttributes = @{
		NSForegroundColorAttributeName: [UIColor systemRedColor],
		NSFontAttributeName: [UIFont boldSystemFontOfSize:ToolbarFontPointSize]
	};

	NSMutableParagraphStyle *paragraphStyle = [[NSMutableParagraphStyle alloc] init];
	paragraphStyle.alignment = NSTextAlignmentLeft;
	_paragraphAttributes = @{NSParagraphStyleAttributeName: paragraphStyle};
	
	// Initialize with empty strings
	_statusMessage1 = [[NSMutableAttributedString alloc] initWithString:@" " attributes:_boldAttributes];
	_statusMessage2 = [[NSMutableAttributedString alloc] initWithString:@" " attributes:_lightAttributes];
	_statusMessage3 = [[NSMutableAttributedString alloc] initWithString:@" " attributes:_lightAttributes];
	_display = [[NSMutableAttributedString alloc] initWithString:@" " attributes:_paragraphAttributes];
}

- (CGSize)intrinsicContentSize {
	return CGSizeMake(230.0, 44.0);
}

- (void)updatePageStatus:(MADReportPosition)reportPosition {
	os_log_debug(OS_LOG_DEFAULT, "%s: currentPage=%ld totalPages=%ld thread=%@ label=%p",
				 __PRETTY_FUNCTION__, (long)reportPosition.currentPage,
				 (long)reportPosition.totalPages, NSThread.currentThread.description, self);
	// Perform string formatting off main thread
	NSString *localizedPageOfPages;
	if (reportPosition.totalPages == 0) {
		localizedPageOfPages = NSLocalizedString(MADTextNothingToDisplay, MADTextNothingToDisplay);
	} else {
		NSString *page = [NSNumberFormatter localizedStringFromNumber:@(reportPosition.currentPage + 1)
														 numberStyle:NSNumberFormatterDecimalStyle];
		NSString *total = [NSNumberFormatter localizedStringFromNumber:@(reportPosition.totalPages)
														  numberStyle:NSNumberFormatterDecimalStyle];
		localizedPageOfPages = [NSString localizedStringWithFormat:
			NSLocalizedString(MADTextPageXofY, MADTextPageXofY),
			(long long)reportPosition.totalPages, page, total];
	}

	__weak MADLabelStatus *weakSelf = self;
	MADLabelStatusRunOnMain(^{
		[weakSelf updateStatusWithPageNumber:localizedPageOfPages];
	});
}

- (void)updateRefreshStarted {
	NSString *refreshing = NSLocalizedString(MADTextRefreshing, MADTextRefreshing);
	__weak MADLabelStatus *weakSelf = self;
	MADLabelStatusRunOnMain(^{
		[weakSelf updateStatusWithFormattingPage:refreshing];
	});
}

- (void)updateFormattingStarted {
	NSString *formatting = NSLocalizedString(MADTextFormatting, MADTextFormatting);
	__weak MADLabelStatus *weakSelf = self;
	MADLabelStatusRunOnMain(^{
		[weakSelf updateStatusWithFormattingPage:formatting];
	});
}

- (void)updateRecordsReadStatusWithNumberOfPagesFormatted:(NSNumber *)numberOfRecs {
	NSString *decimalString = [NSNumberFormatter localizedStringFromNumber:numberOfRecs numberStyle:NSNumberFormatterDecimalStyle];
	NSString *readRecords = [NSString stringWithFormat:NSLocalizedString(MADTextFormattingPage, MADTextFormattingPage), decimalString];

	__weak MADLabelStatus *weakSelf = self;
	MADLabelStatusRunOnMain(^{
		// The formatting progress and the final page position share the third
		// line: while pages format it counts up here, and the final
		// -updatePageStatus: replaces it with the page position.  The records
		// count keeps its own line, so the formatting never stomps it.
		[weakSelf updateStatusWithFormattingPage:readRecords];
	});
}

- (void)updateRecordsReadStatusWithNumberOfRecordsRead:(NSNumber *)numberOfRecs {
	NSString *grouped = [NSNumberFormatter localizedStringFromNumber:numberOfRecs
														 numberStyle:NSNumberFormatterDecimalStyle];
	NSString *readRecords = [NSString localizedStringWithFormat:
		NSLocalizedString(MADTextReadRecords, MADTextReadRecords),
		(long long)numberOfRecs.unsignedLongLongValue, grouped];
	
	__weak MADLabelStatus *weakSelf = self;
	MADLabelStatusRunOnMain(^{
		[weakSelf updateStatusWithRecordsRead:readRecords];
	});
}

- (void)displayNoCache {
	__weak MADLabelStatus *weakSelf = self;
	NSString *noCache = NSLocalizedString(MADTextNoCache, MADTextNoCache);
	MADLabelStatusRunOnMain(^{
		[weakSelf updateStatusWithTime:noCache];
	});
}

- (void)updateStatusWithTime:(NSString *)message {
	[self safelyUpdateAttributedString:self.statusMessage1
						  withNewString:message
							attributes:self.boldAttributes];
}

- (void)updateStatusWithRecordsRead:(NSString *)message {
	[self safelyUpdateAttributedString:self.statusMessage2
						  withNewString:message
							attributes:self.lightAttributes];
}

- (void)updateStatusWithFormattingPage:(NSString *)message {
	os_log_debug(OS_LOG_DEFAULT, "%s: message='%@' thread=%@ label=%p",
				 __PRETTY_FUNCTION__, message, NSThread.currentThread.description, self);
	[self safelyUpdateAttributedString:self.statusMessage3
						  withNewString:message
							attributes:self.lightAttributes];
}

- (void)updateStatusWithPageNumber:(NSString *)message {
	os_log_debug(OS_LOG_DEFAULT, "%s: message='%@' thread=%@ label=%p",
				 __PRETTY_FUNCTION__, message, NSThread.currentThread.description, self);
	[self safelyUpdateAttributedString:self.statusMessage3
						  withNewString:message
							attributes:self.lightAttributes];
}

- (void)safelyUpdateAttributedString:(NSMutableAttributedString *)target
					   withNewString:(NSString *)newString
						 attributes:(NSDictionary *)attributes {
	// Ensure we're on main thread for all mutations
	if (![NSThread isMainThread]) {
		__weak MADLabelStatus *weakSelf = self;
		MADLabelStatusRunOnMain(^{
			[weakSelf safelyUpdateAttributedString:target
									 withNewString:newString
									   attributes:attributes];
		});
		return;
	}

	// Keep the error status visible until the viewer explicitly clears it; a late
	// progress delivery from the failing run must not erase the failure.
	if (_displayingErrorStatus) {
		return;
	}

	[target replaceCharactersInRange:NSMakeRange(0, target.length)
						  withString:newString ?: @""];
	[target setAttributes:attributes range:NSMakeRange(0, target.length)];
	
	[self updateDisplay];
}

- (BOOL)isDisplayingErrorStatus {
	return _displayingErrorStatus;
}

- (void)displayErrorStatus:(NSString *)message detail:(nullable NSString *)detail {
	NSString *text = [message copy] ?: @"";
	NSString *detailCopy = detail.length > 0 ? [detail copy] : nil;
	__weak MADLabelStatus *weakSelf = self;
	MADLabelStatusRunOnMain(^{
		MADLabelStatus *strongSelf = weakSelf;
		if (!strongSelf) return;
		strongSelf->_displayingErrorStatus = YES;
		[strongSelf.statusMessage1 replaceCharactersInRange:NSMakeRange(0, strongSelf.statusMessage1.length)
												 withString:text];
		[strongSelf.statusMessage1 setAttributes:strongSelf.errorAttributes
										   range:NSMakeRange(0, strongSelf.statusMessage1.length)];
		[strongSelf.statusMessage2 replaceCharactersInRange:NSMakeRange(0, strongSelf.statusMessage2.length)
												 withString:@""];
		[strongSelf.statusMessage3 replaceCharactersInRange:NSMakeRange(0, strongSelf.statusMessage3.length)
												 withString:@""];
		strongSelf.accessibilityLabel = text;
		strongSelf.accessibilityValue = detailCopy;
		strongSelf.accessibilityHint = nil;
		[strongSelf updateDisplay];
	});
}

- (void)clearErrorStatus {
	__weak MADLabelStatus *weakSelf = self;
	MADLabelStatusRunOnMain(^{
		MADLabelStatus *strongSelf = weakSelf;
		if (!strongSelf || !strongSelf->_displayingErrorStatus) return;
		strongSelf->_displayingErrorStatus = NO;
		[strongSelf.statusMessage1 replaceCharactersInRange:NSMakeRange(0, strongSelf.statusMessage1.length)
												 withString:@" "];
		[strongSelf.statusMessage1 setAttributes:strongSelf.boldAttributes
										   range:NSMakeRange(0, strongSelf.statusMessage1.length)];
		[strongSelf.statusMessage2 replaceCharactersInRange:NSMakeRange(0, strongSelf.statusMessage2.length)
												 withString:@" "];
		[strongSelf.statusMessage2 setAttributes:strongSelf.lightAttributes
										   range:NSMakeRange(0, strongSelf.statusMessage2.length)];
		[strongSelf.statusMessage3 replaceCharactersInRange:NSMakeRange(0, strongSelf.statusMessage3.length)
												 withString:@" "];
		[strongSelf.statusMessage3 setAttributes:strongSelf.lightAttributes
										   range:NSMakeRange(0, strongSelf.statusMessage3.length)];
		strongSelf.accessibilityLabel = nil;
		strongSelf.accessibilityValue = nil;
		strongSelf.accessibilityHint = nil;
		[strongSelf updateDisplay];
	});
}

- (void)updateDisplay {
	// Reuse existing display string
	[self.display replaceCharactersInRange:NSMakeRange(0, self.display.length)
					  withAttributedString:self.statusMessage1];
	
	if (self.statusMessage2.length > 0) {
		[self.display appendAttributedString:self.statusMessage2];
	}
	
	if (self.statusMessage3.length > 0) {
		[self.display appendAttributedString:self.statusMessage3];
	}
	
	// Apply paragraph style once to the entire string
	[self.display addAttributes:self.paragraphAttributes
						  range:NSMakeRange(0, self.display.length)];
	
	self.attributedText = self.display;
}

@end
