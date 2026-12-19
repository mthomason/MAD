//
//  MTActivityItemProviderPdf.m
//  MAD
//
//  Created by Michael Thomason on 2/21/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import "MADActivityItemProviderPdf.h"
#import "MADActivityItemProviderDelegate.h"

#import <UIKit/UIGraphics.h>
#import <UIKit/UIActivity.h>
#import <UIKit/UIActivityViewController.h>
#import <UIKit/UIWindow.h>
#import <UIKit/UILabel.h>
#import <UIKit/UIImageView.h>

#import <MADCocoaExtensions/CGGeometry+Extras.h>
#import <MADCocoaExtensions/UIApplication+Helpers.h>

#import "MADocument.h"
#import "MADocumentResult.h"
#import "MADReportFormatter.h"
#import "MADPrintPageRenderer.h"

#import "MADActivityIndicator.h"
#import "MTPaper.h"
#import <MADSqlite3/MADDataTableFast.h>
#import "MADNotificationDidFormatPage.h"

static inline CGFloat halfinch(void);
static inline CGRect CellDefaultBounds(void);
static inline UIEdgeInsets PdfBorder(void);
static inline CGRect PdfTrimBox(CGRect);

static inline CGFloat halfinch(void) { return 72.0000 / 72.0000; }
static inline CGRect CellDefaultBounds(void) { return MADRectOfSize(CGSizeMake(230.0000f, 200.0000f)); }
static inline UIEdgeInsets PdfBorder(void) { return UIEdgeInsetsMake(halfinch(), halfinch(), halfinch(), halfinch()); }
static inline CGRect PdfTrimBox(CGRect rect) { return UIEdgeInsetsInsetRect(rect, PdfBorder()); }

@interface  MADActivityItemProviderPdf ()
	<MADDocumentStatusProtocol>
	@property (nonatomic, weak, readwrite) UIActivityViewController *activityViewController;
	@property (nonatomic, weak, readwrite) MADActivityIndicator *activityIndicatorController;
@end

@implementation MADActivityItemProviderPdf

- (id)activityViewController:(UIActivityViewController *)activityViewController
		 itemForActivityType:(NSString *)activityType {
	
	id result = [super activityViewController: activityViewController
						  itemForActivityType: activityType];
	
	self.activityViewController = activityViewController;
	
	return result;
	
}

- (NSString *)activityViewController:(UIActivityViewController *)activityViewController
   dataTypeIdentifierForActivityType:(NSString *)activityType {
   
	self.activityViewController = activityViewController;
	return activityType == nil ? @"" : [super activityViewController: activityViewController
								   dataTypeIdentifierForActivityType: activityType];
}

- (UIImage *)activityViewController:(UIActivityViewController *)activityViewController
	  thumbnailImageForActivityType:(NSString *)activityType suggestedSize:(CGSize)size {
	self.activityViewController = activityViewController;
	return [super activityViewController: activityViewController
		   thumbnailImageForActivityType: activityType suggestedSize: size];
}

- (id)activityViewControllerPlaceholderItem:(UIActivityViewController *)activityViewController {
	self.activityViewController = activityViewController;
	return [super activityViewControllerPlaceholderItem:activityViewController];
}

- (id)item {
	id item = nil;
	UIActivityViewController *activityViewController = _activityViewController;
	if ([self.activityType caseInsensitiveCompare:UIActivityTypePrint] == NSOrderedSame) {    //Printer
		if (activityViewController.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
			[self.delegate showPrintDialog]; //Need some help getting out of this popover!!!
		}
		item = self.placeholderItem;
	} else {                                                                                    //Return URL to PDF printout.
		MADocument *document = self.document;
		NSError *verifyError = nil;
		if (document != nil && ![document verifyCurrentResultForExportWithError:&verifyError]) {
			// Refuse before replacing preview.pdf or starting a PDF context.
			return nil;
		}
		NSString *temporaryDirectoryPath = NSTemporaryDirectory();
		NSURL *temporaryDirectory = [NSURL fileURLWithPath: temporaryDirectoryPath];
		item = [temporaryDirectory URLByAppendingPathComponent:@"preview.pdf"];
		
		if (![self writeToPdf:item withViewController:activityViewController]) {
			[[NSFileManager defaultManager] removeItemAtURL:item error:NULL];
			item = nil;
		}
	}
	return item;
}

- (void)setStatusText:(NSString *)text {
	NSString *statusText = text.copy;
	[self.activityIndicatorController.status setText:statusText];
}

- (BOOL)writeToPdf:(NSURL *)fileURL withViewController:(UIViewController *)window {

	MADocument *verifiedDocument = self.document;
	NSError *verifyError = nil;
	if (verifiedDocument != nil && ![verifiedDocument verifyCurrentResultForExportWithError:&verifyError]) {
		return NO;
	}
	[self disableUserInteraction:window.view];

	UIView *mainWindow = [[UIApplication sharedApplication] safeKeyWindow];

	MADActivityIndicator *activityView = [[MADActivityIndicator alloc] initWithFrame:CellDefaultBounds()];
	activityView.center = mainWindow.center;
	
	[mainWindow performSelectorOnMainThread: @selector(addSubview:)
								 withObject: activityView
							  waitUntilDone: YES];
	
	MADocument *document = _document;
	self.activityIndicatorController = activityView;
	//document.statusLabel = activityView;
	document.documentStatusProtocol = self;
	
	typeof(document) __weak weakdoc = document;
	
	dispatch_semaphore_t s1 = dispatch_semaphore_create(0);
	dispatch_queue_t dipatchQueue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0);
	__block BOOL wrote = NO;
	
	dispatch_async(dipatchQueue, ^{
		
		MADocument *sdocument = weakdoc;
		NSDictionary <NSString *, NSString *> *options = [[NSDictionary alloc] initWithObjectsAndKeys: @"MAD® Designer", (NSString *)kCGPDFContextCreator, nil];
		MTPaper *activePaper = sdocument.paper ?: [[MTPaper alloc] initWithType: MTPaperTypeLetter];
		CGRect letterRect = activePaper.bounds;
		NSArray *sortDescriptors = sdocument.sortDescriptors;
		
		[sdocument.dataTable sortUsingDescriptors:sortDescriptors];
		MADReportFormatter *reportFormatter;
		reportFormatter = [[MADReportFormatter alloc] initWithDocument: sdocument
															   options: MADReportFormatterOptionsMargin];
		reportFormatter.overrideIdentifier = @"madpreview";
		reportFormatter.didRefresh = YES;
		reportFormatter.layoutSize = letterRect.size;
		
		[[NSNotificationCenter defaultCenter] addObserver: sdocument
												 selector: @selector(reportFormatterDidFormatPage:)
													 name: MADNotificationDidFormatPagesName
												   object: reportFormatter];
		
		
		[reportFormatter setMarginUsingPrintableRect:PdfTrimBox(letterRect)];
		[reportFormatter format:letterRect.size contentChanged:NO];
		MADReportFormatter *documentFormatter = sdocument.reportFormatter;
		BOOL layoutFailed = reportFormatter.renderError != nil ||
			(documentFormatter != nil && documentFormatter.renderError != nil);
		
		
		[[NSNotificationCenter defaultCenter] removeObserver: sdocument
														name: MADNotificationDidFormatPagesName
													  object: reportFormatter];
		
		MADPrintPageRenderer *printPageRenderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
		
		NSString *filePath = [fileURL.path copy];
		UIGraphicsBeginPDFContextToFile(filePath, letterRect, options);
		
		NSValue *trimBox = [NSValue valueWithCGRect:PdfTrimBox(letterRect)];
		NSDictionary <NSString *, NSValue *> *boxInfo;
		boxInfo = [[NSDictionary alloc] initWithObjectsAndKeys:
					trimBox, (__bridge NSString *)kCGPDFContextTrimBox, nil];
		
		id pagesWrapper = [[NSNumber alloc] initWithUnsignedInteger: reportFormatter.numberOfPages];
		
		id totalPages = [NSNumberFormatter localizedStringFromNumber: pagesWrapper
														 numberStyle: NSNumberFormatterDecimalStyle];
		
		BOOL pageFailed = layoutFailed;
		for (NSUInteger i=0; !pageFailed && i<reportFormatter.numberOfPages; i++) {
			UIGraphicsBeginPDFPageWithInfo(letterRect, boxInfo);
			NSError *pageError = nil;
			if (![printPageRenderer drawPageAtIndex:(NSInteger)i inRect:PdfTrimBox(letterRect) error:&pageError]) {
				pageFailed = YES;
				break;
			}
			
			NSString *page  = [NSNumberFormatter localizedStringFromNumber: @(i+1)
															   numberStyle: NSNumberFormatterDecimalStyle];

			NSString *text = [[NSString alloc] initWithFormat:
				NSLocalizedString(@"Drawing page %1$@ of %2$@.", @"Progress while drawing a PDF; current and total pages."),
				page, totalPages];
			
			[[NSOperationQueue mainQueue] addOperationWithBlock:^{
				activityView.status.text = text.copy;
			}];
			
		}
		UIGraphicsEndPDFContext();
		wrote = !pageFailed;
		
		dispatch_semaphore_signal(s1);
		
	});
	dispatch_semaphore_wait(s1, DISPATCH_TIME_FOREVER);
	if (!wrote) {
		[[NSFileManager defaultManager] removeItemAtURL:fileURL error:NULL];
	}
	[[NSOperationQueue mainQueue] addOperationWithBlock:^{
		if (!wrote) {
			[self setStatusText:NSLocalizedString(@"The report could not be rendered.", @"Status when a PDF export failed to render a report page.")];
		}
		[activityView removeFromSuperview];
		window.view.userInteractionEnabled = YES;
	}];
	return wrote;
}

- (void)disableUserInteraction:(UIView *)view {
	for (UIView *subview in view.subviews) {
		if ([subview isKindOfClass:[UILabel class]]) {
			[(UILabel *)subview performSelectorOnMainThread:@selector(setTextColor:) withObject:[UIColor lightGrayColor] waitUntilDone:NO];
		} else if ([subview isKindOfClass:[UIImageView class]]) {
			dispatch_queue_t dipatchQueueMain = dispatch_get_main_queue();
			dispatch_sync(dipatchQueueMain, ^{
				subview.alpha = 1.0/3.0;
			});
		}
		[self disableUserInteraction:subview];
	}
}

@end
#endif
