//
//  MADViewerController+PrintingAndExport.m
//  Reports
//
//  Created by Michael Thomason on 3/1/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADViewerController+PrintingAndExport.h"

@interface MADViewerController (PrintingAndExportPrivate)
- (void)reportPrintFailureWithError:(nullable NSError *)error renderer:(nullable MADPrintPageRenderer *)renderer;
@end

@implementation MADViewerController (PrintingAndExport)

// UIKit's print path cannot return an error from its void page draw callback and
// its dialog completion handler may report only a job error. Surface either the
// completion error or the renderer's recorded page failure to the user. A plain
// user cancellation (no error, no renderer failure) reports nothing. Reporting
// happens after UIKit has drawn/spooled; this does not buffer the report to
// prevent a print job from starting.
- (void)reportPrintFailureWithError:(nullable NSError *)error renderer:(nullable MADPrintPageRenderer *)renderer {
	NSError *failure = error ?: renderer.renderError;
	if (failure == nil) return;
	NSString *title = NSLocalizedString(@"Could Not Print Report", @"Print alert title when a print job or report page failed.");
	NSString *fallback = NSLocalizedString(@"The report could not be rendered.", @"Print alert fallback when a print failure has no detail.");
	NSString *detail = [MADViewerController errorDetailForError:failure fallback:fallback];
	NSString *message = detail.length > 0 ? detail : fallback;
	__weak MADViewerController *weakSelf = self;
	dispatch_async(dispatch_get_main_queue(), ^{
		MADViewerController *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		[strongSelf presentAlertWithTitle:title message:message];
	});
}

#pragma mark -
#pragma mark MADPrintingProtocol

- (MADPrintPageRenderer *)printPageRenderer {
	return self.printPageRendererReport;
}

#pragma mark -
#pragma mark UIDocumentInteractionControllerDelegate

- (UIViewController *)documentInteractionControllerViewControllerForPreview:(UIDocumentInteractionController * __unused)controller {
	return self.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad ? self.navigationController : self;
}

- (void)documentInteractionControllerDidEndPreview:(UIDocumentInteractionController * __unused)controller {
	NSURL *temporaryFile = [[NSURL fileURLWithPath: NSTemporaryDirectory()] URLByAppendingPathComponent:@"preview.pdf"];
	NSError *error = nil;
	BOOL success = [[NSFileManager defaultManager] removeItemAtURL:temporaryFile
															 error:&error];
	if (!success && error != nil) {
		os_log_error(GetDesignerLog(), "Error: %@", error);
	}
	NSAssert(success, @"Failed to delete file.");
}

- (UIViewController *)previewViewControllerForInteractionController:(UIDocumentInteractionController * __unused)controller {
	return self;
}

- (void)prepareForInteractionController:(UIDocumentInteractionController * __unused)controller
							 completion:(void (^)(BOOL))completion {
	completion(YES);
}

#pragma mark -
#pragma mark Actions & Activities

- (BOOL)verifyResultForExportWithTitle:(NSString *)title {
	MADocument *document = self.document;
	NSError *verifyError = nil;
	if (document != nil && [document verifyCurrentResultForExportWithError:&verifyError]) {
		return YES;
	}
	if (document == nil) {
		verifyError = [NSError errorWithDomain:MADocumentErrorDomain
											code:MADocumentErrorResultMissing
										userInfo:@{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"There is no report result to print or export. Refresh the report first.",
				@"Export refusal when no result is installed.") }];
	}
	[self presentVerificationFailureWithTitle:title
										error:verifyError
									 fallback:NSLocalizedString(@"The displayed result cannot be printed or exported. Refresh the report before trying again.",
										 @"Fallback message when a result fails verification before printing or exporting.")];
	return NO;
}

- (IBAction)activity:(id)sender {
	NSString *exportTitle = NSLocalizedString(@"Export Unavailable", @"Alert title when export is unavailable.");
	if (![self verifyResultForExportWithTitle:exportTitle]) return;
	_activityExporting = YES;
	self.pageSlider.enabled = NO;
	
	MADActivityItemProviderPdf *activityItemProviderPdf = self.activityItemProviderPdf;
	activityItemProviderPdf.delegate = self;
	NSArray *activityItems = [[NSArray alloc] initWithObjects: activityItemProviderPdf, nil];
	self.activityItemProviderPdf = activityItemProviderPdf;
	
	MADActivityReportPrintPreview *printPreview = [[MADActivityReportPrintPreview alloc] init];
	printPreview.delegate = self;
	
	NSArray *applicationActivities = [[NSArray alloc] initWithObjects: printPreview, nil];
	
	UIActivityViewController *activityViewController = [[UIActivityViewController alloc] initWithActivityItems:activityItems
																						 applicationActivities:applicationActivities];

	MADViewerController * __weak weakself = self;

	activityViewController.completionWithItemsHandler = ^(NSString *activityType, BOOL completed,
														  NSArray *__unused returnedItems, NSError *__unused activityError) {
		MADViewerController *sself = weakself;
		sself.pageSlider.enabled = YES;
		sself->_activityExporting = NO;
		if (completed || (!completed && activityType == nil)) {
			[(MADTabBarController *)sself.tabBarController enableTabBarItems];
		} else {
			if (activityType.length > 0) {
				if ([activityType caseInsensitiveCompare:UIActivityTypePrint] == NSOrderedSame) {
					id document = sself.document;
					[document updatePrintingReportFormatter];
					MADPrintPageRenderer *printPageRenderer = [[MADPrintPageRenderer alloc] initWithDataSource: document];
					
					[UIPrintInteractionController sharedPrintController].delegate = document;
					[UIPrintInteractionController sharedPrintController].printPageRenderer = printPageRenderer;
					if (self.traitCollection.userInterfaceIdiom != UIUserInterfaceIdiomPad) {

						[MADViewerController setNavigationBarAppearanceHighlighted];
						MADViewerController * __weak weakself2 = sself;
						[[UIPrintInteractionController sharedPrintController] presentAnimated:YES completionHandler:^(UIPrintInteractionController *__unused printInteractionController, BOOL animatinCompleted, NSError *error) {
							MADViewerController *sself2 = weakself2;
							if (animatinCompleted) {
								[MADViewerController setNavigationBarAppearanceTinted];

								sself2.pageSlider.enabled = YES;
								sself2->_activityExporting = NO;
								[(MADTabBarController *)sself2.tabBarController enableTabBarItems];
							}
							[sself2 reportPrintFailureWithError:error renderer:printPageRenderer];
						}];
					}
				}
			} else {
				[(MADTabBarController *)sself.tabBarController enableTabBarItems];
			}
		}
	};
	activityViewController.modalPresentationStyle = UIModalPresentationPopover;
	
	UIPopoverPresentationController *ppc = activityViewController.popoverPresentationController;
	ppc.barButtonItem = sender;
	
	[self presentViewController:activityViewController animated:YES completion:nil];
	[self.tabBarController disableTabBarItems];
}

- (MADActivityItemProviderPdf *)activityItemProviderPdf {
	NSString *temporaryDirectoryPath = NSTemporaryDirectory();
	NSURL *temporaryDirectory = [NSURL fileURLWithPath: temporaryDirectoryPath];
	NSURL *urlEmpty = [temporaryDirectory URLByAppendingPathComponent:@"preview.pdf"];
	MADActivityItemProviderPdf *activityItemProviderPdf = [[MADActivityItemProviderPdf alloc] initWithPlaceholderItem:urlEmpty];
	activityItemProviderPdf.document = self.document;
	return activityItemProviderPdf;
}

#pragma mark -
#pragma mark MTActivityItemProviderDelegate

- (void)showPrintDialog {
	MADViewerController * __weak weakself = self;
	dispatch_async(dispatch_get_main_queue(), ^{
		UIPrintInteractionController *sharedController = [UIPrintInteractionController sharedPrintController];
		if (sharedController) {
			MADViewerController *sself = weakself;
			if (!sself) return;
			NSString *printTitle = NSLocalizedString(@"Print Unavailable", @"Alert title when printing is unavailable.");
			if (![sself verifyResultForExportWithTitle:printTitle]) {
				sself.pageSlider.enabled = YES;
				[sself.tabBarController enableTabBarItems];
				return;
			}
			sself.pageSlider.enabled = NO;
			MADocument *document = sself.document;
			document.activityDelegate = sself;
			[document updatePrintingReportFormatter];
			MADPrintPageRenderer *printPageRenderer = [[MADPrintPageRenderer alloc] initWithDataSource: document];
			sharedController.printPageRenderer = printPageRenderer;
			sharedController.delegate = document;

			MADViewerController * __weak weakself2 = sself;
			[sharedController presentFromBarButtonItem: sself.barButtonItemActivity
											  animated: YES
									 completionHandler: ^(UIPrintInteractionController *__unused pic, BOOL __unused completed, NSError *error) {
				MADViewerController *sself2 = weakself2;
				sself2.pageSlider.enabled = YES;
				[sself2.tabBarController enableTabBarItems];
				[sself2 reportPrintFailureWithError:error renderer:printPageRenderer];
			}];
		}
	});
}

#pragma mark -
#pragma mark MADActivityProtocol

- (UIViewController *)activeViewController { return self; }

@end

#pragma mark -
#pragma mark MADOperationLoadPrintPageRender

@interface MADOperationLoadPrintPageRender ()
@property (readwrite, nonatomic, weak) MADocument *document;
@property (readwrite, nonatomic, weak) MADPrintPageRenderer *printPageRenderer;
@end

@implementation MADOperationLoadPrintPageRender

- (instancetype)initWithDocument:(MADocument *)document {
	if (self = [super init]) {
		[self setDocument: document];
	}
	return self;
}

- (void)main {
	MADPrintPageRenderer *printPageRenderer = nil;
	MADocument *document = self.document;

	if (!self.isCancelled) {
		printPageRenderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
		self.printPageRenderer = printPageRenderer;
	}
	
	if (!self.isCancelled && printPageRenderer == nil) {
		[document activeDocumentModel];
		printPageRenderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
		self.printPageRenderer = printPageRenderer;
	}
	
	if (!self.isCancelled) {
		document.reportFormatter.didRefresh = NO;
	}
}

@end

#pragma mark -
#pragma mark MADOperationLoadDocument

@interface MADOperationLoadDocument ()
@property (readwrite, nonatomic, weak) MADocument *document;
@end

@implementation MADOperationLoadDocument {
	BOOL _executing;
	BOOL _finished;
}

- (void)observeValueForKeyPath:(NSString *)keyPath
					  ofObject:(id)object
						change:(NSDictionary <NSKeyValueChangeKey, id> *)change
					   context:(void *)context {
	[super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (instancetype)initWithDocument:(MADocument *)document {
	if (self = [super init]) {
		[self setDocument: document];
		_executing = NO;
		_finished = NO;
	}
	return self;
}

- (BOOL)isAsynchronous {
	return YES;
}

- (BOOL)isFinished { return _finished; }

- (BOOL)isExecuting { return _executing; }

- (void)main {
	MADocument *document = self.document;
	
	if (![self isCancelled]) {
		document.limitResultsDesignMode = [MADStoreKitController sharedObject].isReportingLimited;
	}
	
	if (![self isCancelled]) {
		[document activeDocumentModel];
		[document resetMainQuery];
	}
	
	if (![self isCancelled]) {
		[document prepareForQuery];
	}
	
	if (![self isCancelled]) {
		if (![document.reportFormatter loadFromCache: document.paper.paperSize]) {
			os_log_error(GetDesignerLog(), "Viewer layout cache load failed: %@",
						 document.reportFormatter.renderError);
		}
		
		[self willChangeValueForKey:NSStringFromSelector(@selector(isFinished))];
		_finished = YES;
		[self didChangeValueForKey:NSStringFromSelector(@selector(isFinished))];
		
		[self willChangeValueForKey:NSStringFromSelector(@selector(isExecuting))];
		_executing = NO;
		[self didChangeValueForKey:NSStringFromSelector(@selector(isExecuting))];
	} else {
		[self willChangeValueForKey:NSStringFromSelector(@selector(isFinished))];
		_finished = YES;
		[self didChangeValueForKey:NSStringFromSelector(@selector(isFinished))];
		
		[self willChangeValueForKey:NSStringFromSelector(@selector(isExecuting))];
		_executing = NO;
		[self didChangeValueForKey:NSStringFromSelector(@selector(isExecuting))];
	}
}

@end
