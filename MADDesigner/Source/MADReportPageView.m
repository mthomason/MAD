//
//  MADReportPageView.m
//  Reports
//
//  Created by Michael Thomason on 2/8/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportPageView.h"
#import "MADPageStatusView.h"
#import "MADReportPageViewProtocol.h"
#import "MADTextPosition.h"
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADPrivateStorage.h>

#import <MAD/MADNotificationFileUpdate.h>
#import <MAD/MADImageThumbnail.h>
#import <MAD/MADPrintPageRenderer.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADVisiblePageAggregateScheduler.h>

#import <UIKit/UIGraphics.h>
#import <UIKit/UILabel.h>
#import <UIKit/UIColor.h>
#import <UIKit/UIFont.h>
#import <UIKit/UIAccessibility.h>
#import <UIKit/NSStringDrawing.h>
#import <QuartzCore/QuartzCore.h>

static const CGFloat PageCounterWidth = 99.0;
static const CGFloat PageCounterHeight = 33.0;
static const CGFloat PageCounterBuffer = 10.0;

static NSString *MADRenderErrorDetail(NSError * _Nullable error, NSString *fallback) {
	if (error == nil) return fallback;
	NSString *desc = error.localizedDescription;
	if (desc.length == 0) desc = fallback;
	NSString *reason = error.localizedFailureReason;
	if (reason.length > 0 && ![reason isEqualToString:desc] && ![desc containsString:reason]) {
		return [NSString stringWithFormat:@"%@ — %@", desc, reason];
	}
	return desc;
}

@interface MADReportPageView ()
@property (nonatomic, strong, readwrite, nullable) NSError *renderError;
@property (nonatomic, strong, nullable) NSError *lastReportedRenderError;
@property (nonatomic, assign) NSUInteger lastReportedRenderPage;
@property (nonatomic, assign, readwrite) BOOL hasPendingAggregate;
+ (NSError *)fallbackRenderError;
- (void)displayRenderFailure:(NSError *)error;
- (void)notifyRenderFailure:(NSError *)error pageNumber:(NSUInteger)pageNumber;
@end

@implementation MADReportPageView {
	BOOL _firstTime;
	BOOL _displaysPageCounter;
}

- (void)dealloc {
	_delegatePage = nil;
}

- (instancetype)init {
	if (self = [super init]) {
		[self setup];
	}
	return self;
}

- (instancetype)initWithCoder:(NSCoder *)aDecoder {
	if (self = [super initWithCoder:aDecoder]) {
		[self setup];
	}
	return self;
}

- (instancetype)initWithFrame:(CGRect)frame {
	if (self = [super initWithFrame:frame]) {
		[self setup];
	}
	return self;
}

- (void)layoutSubviews {
	[super layoutSubviews];
	if (_firstTime) {
		_firstTime = NO;
		if (_displaysPageCounter) {
			[self displayPageCounterIndicator];
		}
	}
}

- (void)drawRect:(CGRect)rect {
	[super drawRect: rect];

	if (self.drawBlankPage) return;
	
	@autoreleasepool {
		// Draw Page
		id <MADReportPageViewProtocol> delegatePage = self.delegatePage;
		MADPrintPageRenderer * _Nullable printPageRenderer = [delegatePage printPageRenderer];
		if (printPageRenderer == nil) return;
		NSUInteger pageNumber = [delegatePage pageNumber];
		// Only a page view attached to a window is a visible draw.  An offscreen,
		// detached or stale page view (for example one retained across navigation
		// and redrawn by UIKit) must not steal visible-page ownership or enter the
		// visible-page scheduler's deferral bracket.
		BOOL visibleWindow = (self.window != nil);
		MADVisiblePageAggregateScheduler *scheduler = nil;
		if (visibleWindow && [delegatePage respondsToSelector:@selector(visiblePageAggregateScheduler)]) {
			scheduler = [delegatePage visiblePageAggregateScheduler];
		}
		if (scheduler != nil) {
			[scheduler setVisiblePageIndex:(pageNumber > 0 ? pageNumber - 1 : 0)];
			[scheduler beginDeferral];
		}
		NSError *renderError = nil;
		BOOL drew = [printPageRenderer drawPageAtIndex:((NSInteger)pageNumber) - 1
												inRect:self.bounds
												 error:&renderError];
		if (scheduler != nil) {
			[scheduler endDeferral];
		}
		if (!drew) {
			self.hasPendingAggregate = NO;
			NSError *failure = renderError ?: [self.class fallbackRenderError];
			os_log_error(GetDesignerLog(), "Could not render report page %lu: %@", (unsigned long)pageNumber, failure);
			[self displayRenderFailure:failure];
			[self notifyRenderFailure:failure pageNumber:pageNumber];
			return;
		}

		if (self.renderError != nil) {
			self.renderError = nil;
			self.lastReportedRenderError = nil;
			self.lastReportedRenderPage = 0;
		}
		self.hasPendingAggregate = scheduler != nil && [scheduler hasPendingWorkForVisiblePage];

		if (pageNumber != 1) return;
		// Do not capture a pending page in the cached thumbnail; a later completed
		// draw regenerates it from final values.
		if (self.hasPendingAggregate) return;
		
		os_log_debug(GetDesignerLog(), "%s: Drawing thumbnail", __PRETTY_FUNCTION__);
		MADPrintPageRenderer *renderer = printPageRenderer;
		// Capture the document/thumbnail identity and content revision with the
		// render.  A late completion for an older render, a refresh, a rename or
		// a Save As is discarded instead of publishing a stale thumbnail.
		NSURL *expectedThumbnailURL = [[delegatePage thumbnailURL] copy];
		NSURL *expectedDocumentURL = [[delegatePage documentURL] copy];
		NSUInteger expectedRevision = [delegatePage respondsToSelector:@selector(thumbnailRevision)]
			? [delegatePage thumbnailRevision] : 0;
		__weak typeof(self) weakSelf = self;
		dispatch_async(dispatch_get_main_queue(), ^{
			MADReportPageView *strongSelf = weakSelf;
			if (strongSelf == nil) return;
			id <MADReportPageViewProtocol> currentDelegate = strongSelf.delegatePage;
			if (currentDelegate == nil) return;
			if (![MADReportPageView isThumbnailPublicationCurrentForDelegate:currentDelegate
													expectedThumbnailURL:expectedThumbnailURL
													  expectedDocumentURL:expectedDocumentURL
														expectedRevision:expectedRevision]) return;
			NSURL *thumbnailURL = [[currentDelegate thumbnailURL] copy];
			MADPrintPageRenderer *currentRenderer = [currentDelegate printPageRenderer] ?: renderer;
			UIImage *thumbnail = [MADImageThumbnail newImageThumbnailWithRenderer:currentRenderer];
			if (thumbnail == nil) {
				os_log_error(GetDesignerLog(), "Could not render the thumbnail for %@; keeping any existing file.", thumbnailURL);
				return;
			}

			os_log_debug(GetDesignerLog(), "%s: Created thumbnail", __PRETTY_FUNCTION__);

			dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				NSData *pngImage = UIImagePNGRepresentation(thumbnail);
				if (pngImage == nil) {
					os_log_error(GetDesignerLog(), "Could not encode the thumbnail for %@; keeping any existing file.", thumbnailURL);
					return;
				}
				dispatch_async(dispatch_get_main_queue(), ^{
					MADReportPageView *mainSelf = weakSelf;
					if (mainSelf == nil) return;
					id <MADReportPageViewProtocol> latestDelegate = mainSelf.delegatePage;
					if (latestDelegate == nil) return;
					if (![MADReportPageView isThumbnailPublicationCurrentForDelegate:latestDelegate
															expectedThumbnailURL:thumbnailURL
															  expectedDocumentURL:expectedDocumentURL
																expectedRevision:expectedRevision]) return;
					// The thumbnail is optional derived storage: prepare its managed
					// leaf privately and fail closed (no write) when preparation fails,
					// without affecting the open document.
					NSError *privacyError = nil;
					if (![MADPrivateStorage prepareManagedDirectoryAtURL:thumbnailURL.URLByDeletingLastPathComponent
														 createIfMissing:YES
																   error:&privacyError]) {
						os_log_error(GetDesignerLog(), "Thumbnail cache unavailable for %@: %@",
									 thumbnailURL, privacyError);
						return;
					}
					NSError *error = nil;
					// Atomic: the explorer may be reading the same path while the
					// refresh rewrites it, and a half-written PNG decodes as blank.
					NSDataWritingOptions options = NSDataWritingAtomic | NSDataWritingFileProtectionNone;
					BOOL wroteToUrl = [pngImage writeToURL:thumbnailURL options:options error:&error];
					if (error != nil) {
						os_log_error(GetDesignerLog(), "Error: %@", error);
					} else if (wroteToUrl) {
#if !defined(_WIN32)
						[[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions: @0600 }
														 ofItemAtPath:thumbnailURL.path error:NULL];
#endif
						os_log_debug(GetDesignerLog(), "%s: Wrote thumbnail to URL: %@", __PRETTY_FUNCTION__, thumbnailURL);
						MADNotificationFileUpdate *fileUpdate = [[MADNotificationFileUpdate alloc] initWithURL:[[latestDelegate documentURL] copy]];
						[fileUpdate notify];
						os_log_debug(GetDesignerLog(), "%s: Notifited of file update (thumbnail)", __PRETTY_FUNCTION__);
					}
				});
			});
		});
	}
}

#pragma mark -

+ (BOOL)isThumbnailPublicationCurrentForDelegate:(nullable id <MADReportPageViewProtocol>)delegate
							expectedThumbnailURL:(nullable NSURL *)expectedThumbnailURL
							  expectedDocumentURL:(nullable NSURL *)expectedDocumentURL
								expectedRevision:(NSUInteger)expectedRevision {
	if (delegate == nil || expectedThumbnailURL == nil || expectedDocumentURL == nil) return NO;
	NSURL *thumbnailURL = [delegate thumbnailURL];
	if (thumbnailURL == nil || ![thumbnailURL.path isEqualToString:expectedThumbnailURL.path]) return NO;
	NSURL *documentURL = [delegate documentURL];
	if (documentURL == nil || ![documentURL.path isEqualToString:expectedDocumentURL.path]) return NO;
	NSUInteger currentRevision = [delegate respondsToSelector:@selector(thumbnailRevision)]
		? [delegate thumbnailRevision] : 0;
	if (currentRevision != expectedRevision) return NO;
	return YES;
}

+ (NSError *)fallbackRenderError {
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:MADReportRenderErrorPageBuildFailed
						   userInfo:@{ NSLocalizedDescriptionKey:
		NSLocalizedString(@"Could not render the report.", @"Viewer status line and page message when the report could not be rendered.") }];
}

- (void)displayRenderFailure:(NSError *)error {
	self.renderError = error;
	// Do not leave earlier elements visible as if the page succeeded.
	[[UIColor whiteColor] setFill];
	UIRectFill(self.bounds);

	NSString *message = NSLocalizedString(@"Could not render the report.", @"Viewer status line and page message when the report could not be rendered.");
	NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
	style.alignment = NSTextAlignmentCenter;
	style.lineBreakMode = NSLineBreakByWordWrapping;
	NSDictionary *attributes = @{
		NSFontAttributeName: [UIFont systemFontOfSize:18.0 weight:UIFontWeightMedium],
		NSForegroundColorAttributeName: [UIColor colorWithWhite:0.25 alpha:1.0],
		NSParagraphStyleAttributeName: style
	};
	CGRect textRect = CGRectInset(self.bounds, 36.0, 36.0);
	if (textRect.size.width > 0.0 && textRect.size.height > 0.0) {
		CGRect measured = [message boundingRectWithSize:textRect.size
												options:NSStringDrawingUsesLineFragmentOrigin
											 attributes:attributes
												context:nil];
		CGRect drawRect = CGRectMake(textRect.origin.x,
									 CGRectGetMidY(self.bounds) - measured.size.height * 0.5,
									 textRect.size.width,
									 measured.size.height + 4.0);
		[message drawInRect:drawRect withAttributes:attributes];
	}
}

- (void)notifyRenderFailure:(NSError *)error pageNumber:(NSUInteger)pageNumber {
	NSError *previous = self.lastReportedRenderError;
	if (previous != nil && self.lastReportedRenderPage == pageNumber &&
		[previous.domain isEqualToString:error.domain] &&
		previous.code == error.code &&
		[previous.localizedDescription isEqualToString:error.localizedDescription] &&
		[(previous.localizedFailureReason ?: @"") isEqualToString:(error.localizedFailureReason ?: @"")]) {
		return;
	}
	self.lastReportedRenderError = error;
	self.lastReportedRenderPage = pageNumber;
	id <MADReportPageViewProtocol> delegatePage = self.delegatePage;
	if ([delegatePage respondsToSelector:@selector(reportPageView:didFailToRenderPage:error:)]) {
		[delegatePage reportPageView:self didFailToRenderPage:pageNumber error:error];
	}
}

#pragma mark

- (void)setup {
	_displaysPageCounter = NO;
	_drawBlankPage = NO;
	_firstTime = YES;
	self.backgroundColor = [UIColor whiteColor];
	self.clipsToBounds = NO;
	self.layer.borderWidth = 1.0;
	self.layer.borderColor = [UIColor colorWithWhite:0.0 alpha:0.22].CGColor;
	self.layer.shadowColor = [UIColor blackColor].CGColor;
	self.layer.shadowOpacity = 0.18f;
	self.layer.shadowRadius = 8.0;
	self.layer.shadowOffset = CGSizeMake(0.0, 2.0);
}

#pragma mark -
#pragma mark Page Counter

- (void)displayPageCounterIndicator {

	id <MADReportPageViewProtocol> delegatePage = self.delegatePage;
	if ([delegatePage respondsToSelector:@selector(numberOfPages)]) {
		
		CGRect frame = CGRectMake(CGPointZero.x + self.bounds.size.width - PageCounterWidth - PageCounterBuffer,
								  CGPointZero.y + PageCounterBuffer,
								  PageCounterWidth, PageCounterHeight);
		
		MADPageStatusView *numberView = [[MADPageStatusView alloc] initWithFrame: frame];
		[numberView setPage:[delegatePage pageNumber] ofTotal:[delegatePage numberOfPages]];
		[self addSubview:numberView];
		
		[UIView animateWithDuration: 0.3 delay: 0.0 options: UIViewAnimationOptionCurveEaseIn animations:^{
			
			numberView.alpha = 1.0;
		
		} completion:^(BOOL finished) {
			
			if (finished) {
				
				[UIView animateWithDuration: 0.3 delay: 1.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
					numberView.alpha = 0.0;
				} completion:^(BOOL animateFinished) {
					if (animateFinished) {
						[numberView removeFromSuperview];
					}
				}];
			
			}
		}];
	}
}

#pragma mark - UITextInput
#pragma mark Required

/* Methods for manipulating text.
   Reports don't allow text to be manipulated. */
- (nullable NSString *)textInRange:(UITextRange *)range { return nil; }
- (void)replaceRange:(UITextRange *)range withText:(NSString *)text { }

/* Text may have a selection, either zero-length (a caret) or ranged.  Editing operations are
 * always performed on the text from this selection.  nil corresponds to no selection. */

//@property (nullable, readwrite, copy) UITextRange *selectedTextRange;

/* If text can be selected, it can be marked. Marked text represents provisionally
 * inserted text that has yet to be confirmed by the user.  It requires unique visual
 * treatment in its display.  If there is any marked text, the selection, whether a
 * caret or an extended range, always resides witihin.
 *
 * Setting marked text either replaces the existing marked text or, if none is present,
 * inserts it from the current selection. */

//@property (nullable, nonatomic, readonly) UITextRange *markedTextRange; // Nil if no marked text.
//@property (nullable, nonatomic, copy) NSDictionary *markedTextStyle; // Describes how the marked text should be drawn.

- (void)setMarkedText:(nullable NSString *)markedText selectedRange:(NSRange)selectedRange { /* selectedRange is a range within the markedText */ }
- (void)unmarkText {}

/* The end and beginning of the the text document. */
//@property (nonatomic, readonly) UITextPosition *beginningOfDocument;
//@property (nonatomic, readonly) UITextPosition *endOfDocument;

/*
- (UITextPosition *)beginningOfDocument {
	MADTextPosition *beginning = [[MADTextPosition alloc] init];
	return beginning;
}

- (UITextPosition *)endOfDocument {
	
}
*/
/* Methods for creating ranges and positions. */
/*
- (nullable UITextRange *)textRangeFromPosition:(UITextPosition *)fromPosition toPosition:(UITextPosition *)toPosition {

	
	
}
- (nullable UITextPosition *)positionFromPosition:(UITextPosition *)position offset:(NSInteger)offset {}
- (nullable UITextPosition *)positionFromPosition:(UITextPosition *)position inDirection:(UITextLayoutDirection)direction offset:(NSInteger)offset {}
*/

/* Simple evaluation of positions */
/*
- (NSComparisonResult)comparePosition:(UITextPosition *)position toPosition:(UITextPosition *)other {}
- (NSInteger)offsetFromPosition:(UITextPosition *)from toPosition:(UITextPosition *)toPosition {}
*/

/* A system-provied input delegate is assigned when the system is interested in input changes. */
//@property (nullable, nonatomic, weak) id <UITextInputDelegate> inputDelegate;

/* A tokenizer must be provided to inform the text input system about text units of varying granularity. */
//@property (nonatomic, readonly) id <UITextInputTokenizer> tokenizer;

/* Layout questions. */
/*
- (nullable UITextPosition *)positionWithinRange:(UITextRange *)range farthestInDirection:(UITextLayoutDirection)direction {}
- (nullable UITextRange *)characterRangeByExtendingPosition:(UITextPosition *)position inDirection:(UITextLayoutDirection)direction {}
*/

/* Writing direction */
/*
- (UITextWritingDirection)baseWritingDirectionForPosition:(UITextPosition *)position inDirection:(UITextStorageDirection)direction {}
- (void)setBaseWritingDirection:(UITextWritingDirection)writingDirection forRange:(UITextRange *)range {}
*/

/* Geometry used to provide, for example, a correction rect. */
/*
- (CGRect)firstRectForRange:(UITextRange *)range {}
- (CGRect)caretRectForPosition:(UITextPosition *)position {}
- (NSArray *)selectionRectsForRange:(UITextRange *)range {}       // Returns an array of UITextSelectionRects
*/

/* Hit testing. */
/*
- (nullable UITextPosition *)closestPositionToPoint:(CGPoint)point {}
- (nullable UITextPosition *)closestPositionToPoint:(CGPoint)point withinRange:(UITextRange *)range {}
- (nullable UITextRange *)characterRangeAtPoint:(CGPoint)point {}
*/

#pragma mark Optional
/* return NO to not change text */
/*- (BOOL)shouldChangeTextInRange:(UITextRange *)range replacementText:(NSString *)text {  }*/

/* Text styling information can affect, for example, the appearance of a correction rect.
 * Returns a dictionary containing NSAttributedString keys. */
/*
- (nullable NSDictionary<NSString *,id> *)textStylingAtPosition:(UITextPosition *)position inDirection:(UITextStorageDirection)direction {
	
}
*/

/* To be implemented if there is not a one-to-one correspondence between text positions within range and character offsets into the associated string. */
/*
- (nullable UITextPosition *)positionWithinRange:(UITextRange *)range atCharacterOffset:(NSInteger)offset {
	
}

- (NSInteger)characterOffsetOfPosition:(UITextPosition *)position withinRange:(UITextRange *)range {
	
}
*/

/* An affiliated view that provides a coordinate system for all geometric values in this protocol.
 * If unimplmeented, the first view in the responder chain will be selected. */
//@property (nonatomic, readonly) __kindof UIView *textInputView;

/* Selection affinity determines whether, for example, the insertion point appears after the last
 * character on a line or before the first character on the following line in cases where text
 * wraps across line boundaries. */
//@property (nonatomic) UITextStorageDirection selectionAffinity;

/* This is an optional method for clients that wish to support dictation phrase alternatives. If
 * they do not implement this method, dictation will just insert the most likely interpretation
 * of what was spoken via -insertText:.
 * dictationResult is an array of UIDictationPhrases. */
- (void)insertDictationResult:(NSArray<UIDictationPhrase *> *)dictationResult {
	
}

/* These are optional methods for clients that wish to know when there are pending dictation results. */
- (void)dictationRecordingDidEnd {
	
}
- (void)dictationRecognitionFailed {
	
}

/* The following three optional methods are for clients that wish to support a placeholder for
 * pending dictation results. -insertDictationPlaceholder must return a reference to the
 * placeholder. This reference will be used to identify the placeholder by the other methods
 * (there may be more than one placeholder). */
/*
- (id)insertDictationResultPlaceholder {
	
}

- (CGRect)frameForDictationResultPlaceholder:(id)placeholder {
	
}
*/

/* InsertResult will be NO if the recognition failed. */
- (void)removeDictationResultPlaceholder:(id)placeholder willInsertResult:(BOOL)willInsertResult {}

/* The following three optional methods are for clients that wish to display a floating cursor to
 * guide user manipulation of the selected text range via the system-provided keyboard. If a client
 * does not implement these methods, user feedback will be limited to the outcome after setting the
 * selected text range using positions resulting from hit testing. */
- (void)beginFloatingCursorAtPoint:(CGPoint)point { }
- (void)updateFloatingCursorAtPoint:(CGPoint)point { }
- (void)endFloatingCursor { }


#pragma mark - Accessibility

- (BOOL)isAccessibilityElement {
	return YES;
}

- (NSString *)accessibilityLabel {
	if (self.renderError != nil) {
		return NSLocalizedString(@"The report page could not be rendered.", @"Accessibility label for a report page that could not be rendered.");
	}
	NSUInteger pageNumberValue = [self.delegatePage pageNumber];
	NSNumber *pageNumberWrapper = [[NSNumber alloc] initWithUnsignedInteger:pageNumberValue];
	NSString *pageNumberString = [NSNumberFormatter localizedStringFromNumber: pageNumberWrapper
																  numberStyle: NSNumberFormatterSpellOutStyle];
	NSString *formatString = NSLocalizedString(@"Page %@", @"Accessibility label for a report page; %@ is the page number, spelled out.");
	NSString *pageNumberStringCaps = pageNumberString.capitalizedString;
	return [[NSString alloc] initWithFormat:formatString, pageNumberStringCaps];
}

- (nullable NSString *)accessibilityValue {
	if (self.renderError == nil) {
		if (self.hasPendingAggregate) {
			return NSLocalizedString(@"Calculating…", @"Accessible pending value while a visible report page computes an aggregate in the background.");
		}
		return [super accessibilityValue];
	}
	return MADRenderErrorDetail(self.renderError,
		NSLocalizedString(@"Could not render the report.", @"Viewer status line and page message when the report could not be rendered."));
}

@end
