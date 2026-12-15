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

#import <MAD/MADNotificationFileUpdate.h>
#import <MAD/MADImageThumbnail.h>
#import <MAD/MADPrintPageRenderer.h>

#import <UIKit/UIGraphics.h>
#import <UIKit/UILabel.h>
#import <UIKit/UIColor.h>
#import <QuartzCore/QuartzCore.h>

static const CGFloat PageCounterWidth = 99.0;
static const CGFloat PageCounterHeight = 33.0;
static const CGFloat PageCounterBuffer = 10.0;

@interface MADReportPageView ()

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
		NSError *renderError = nil;
		if (![printPageRenderer drawPageAtIndex:((NSInteger)delegatePage.pageNumber) - 1
										 inRect:self.bounds
										  error:&renderError]) {
			os_log_error(GetDesignerLog(), "Could not render report page: %@", renderError);
			// Do not leave earlier elements visible as if the page succeeded.
			[[UIColor whiteColor] setFill];
			UIRectFill(self.bounds);
			return;
		}
		
		if (delegatePage.pageNumber != 1) return;
		
		os_log_debug(GetDesignerLog(), "%s: Drawing thumbnail", __PRETTY_FUNCTION__);
		MADPrintPageRenderer *renderer = printPageRenderer;
		
		dispatch_async(dispatch_get_main_queue(), ^{
			NSURL *thumbnailURL = [[delegatePage thumbnailURL] copy];
			UIImage *thumbnail = [MADImageThumbnail newImageThumbnailWithRenderer:renderer];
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
				NSError *error = nil;
				// Atomic: the explorer may be reading the same path while the
				// refresh rewrites it, and a half-written PNG decodes as blank.
				NSDataWritingOptions options = NSDataWritingAtomic | NSDataWritingFileProtectionNone;
				BOOL wroteToUrl = [pngImage writeToURL:thumbnailURL options:options error:&error];
				if (error != nil) {
					os_log_error(GetDesignerLog(), "Error: %@", error);
				} else {
					if (wroteToUrl) {
						os_log_debug(GetDesignerLog(), "%s: Wrote thumbnail to URL: %@", __PRETTY_FUNCTION__, thumbnailURL);
						dispatch_async(dispatch_get_main_queue(), ^{
							MADNotificationFileUpdate *fileUpdate = [[MADNotificationFileUpdate alloc] initWithURL:[delegatePage documentURL]];
							[fileUpdate notify];
							os_log_debug(GetDesignerLog(), "%s: Notifited of file update (thumbnail)", __PRETTY_FUNCTION__);
						});
					}
				}
			});
		});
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
	NSUInteger pageNumberValue = [self.delegatePage pageNumber];
	NSNumber *pageNumberWrapper = [[NSNumber alloc] initWithUnsignedInteger:pageNumberValue];
	NSString *pageNumberString = [NSNumberFormatter localizedStringFromNumber: pageNumberWrapper
																  numberStyle: NSNumberFormatterSpellOutStyle];
	NSString *formatString = NSLocalizedString(@"Page %@", @"Accessibility label for a report page; %@ is the page number, spelled out.");
	NSString *pageNumberStringCaps = pageNumberString.capitalizedString;
	return [[NSString alloc] initWithFormat:formatString, pageNumberStringCaps];
}

@end
