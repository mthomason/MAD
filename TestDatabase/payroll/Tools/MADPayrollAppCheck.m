//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  MADPayrollAppCheck.m
//
//  Drives the real macOS MAD Designer app objects (MADMacDocument,
//  MADMacWindowController, Designer/Viewer workspaces, node picker) over the
//  payroll SQLite sample folder and writes PNG/PDF snapshots, report exports,
//  a save-copy/reopen round trip, and a machine summary.
//
//  Usage: MADPayrollAppCheck <samples-dir> <screenshots-dir> <exports-dir>
//

#import <Cocoa/Cocoa.h>
#import <Quartz/Quartz.h>

#import "MADMacDocument.h"
#import "MADMacWindowController.h"
#import "MADMacDesignerViewController.h"
#import "MADMacViewerViewController.h"

#import <MAD/MAD.h>
#import <MADFoundation/MADCredential.h>

@interface MADMacWindowController (MADPayrollAppCheck)
- (NSString *)nodePickerTitleForQuery:(RptqQuery *)query;
@end

@interface MADMacViewerViewController (MADPayrollAppCheck)
@property (nonatomic, readonly) PDFView *pdfView;
@property (nonatomic, readonly) NSTextField *statusLabel;
@property (nonatomic, readonly, nullable) NSError *lastRefreshError;
@property (nonatomic, readonly) NSTableView *rowGridView;
- (BOOL)isShowingRowGrid;
- (void)refreshReportAction:(nullable id)sender;
@end

static int sFailures = 0;
static NSMutableArray<NSDictionary *> *sChecks = nil;

static void CheckPass(NSString *format, ...) {
	va_list args;
	va_start(args, format);
	NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
	va_end(args);
	printf("PASS  %s\n", message.UTF8String);
	[sChecks addObject:@{ @"name": message, @"ok": @YES }];
}

static void CheckFail(NSString *format, ...) {
	va_list args;
	va_start(args, format);
	NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
	va_end(args);
	fprintf(stderr, "FAIL  %s\n", message.UTF8String);
	sFailures++;
	[sChecks addObject:@{ @"name": message, @"ok": @NO }];
}

static void CheckVerify(NSString *name, BOOL ok, NSString *detail) {
	if (ok) CheckPass(@"%@", name);
	else CheckFail(@"%@ (%@)", name, detail ?: @"");
}

static BOOL WaitFor(BOOL (^condition)(void), NSTimeInterval timeout) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (!condition() && deadline.timeIntervalSinceNow > 0) {
		@autoreleasepool {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
	}
	return condition();
}

static BOOL WriteSnapshots(NSWindow *window, NSString *directory, NSString *name) {
	if (window == nil) {
		CheckFail(@"%@: no window to snapshot", name);
		return NO;
	}
	[window layoutIfNeeded];
	NSView *target = window.contentView.superview ?: window.contentView;
	[target layoutSubtreeIfNeeded];
	[target displayIfNeeded];
	NSRect bounds = target.bounds;
	NSData *pdf = [target dataWithPDFInsideRect:bounds];
	if (pdf.length > 0) {
		NSString *pdfPath = [directory stringByAppendingPathComponent:
							 [name stringByAppendingPathExtension:@"pdf"]];
		[pdf writeToFile:pdfPath atomically:YES];
		PDFDocument *pdfDocument = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:pdfPath]];
		PDFPage *page = [pdfDocument pageAtIndex:0];
		if (page != nil) {
			NSRect pageBounds = [page boundsForBox:kPDFDisplayBoxMediaBox];
			NSImage *image = [page thumbnailOfSize:NSMakeSize(pageBounds.size.width * 2.0,
															  pageBounds.size.height * 2.0)
											forBox:kPDFDisplayBoxMediaBox];
			NSBitmapImageRep *imageRep = [[NSBitmapImageRep alloc] initWithData:[image TIFFRepresentation]];
			NSData *viewPNG = [imageRep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
			[viewPNG writeToFile:[directory stringByAppendingPathComponent:
								 [name stringByAppendingString:@"-view.png"]] atomically:YES];
		}
	}
	NSBitmapImageRep *rep = [target bitmapImageRepForCachingDisplayInRect:bounds];
	if (rep == nil) {
		CheckFail(@"%@: could not allocate a snapshot bitmap", name);
		return NO;
	}
	[target cacheDisplayInRect:bounds toBitmapImageRep:rep];
	NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
	if (png.length == 0 || ![png writeToFile:[directory stringByAppendingPathComponent:
							[name stringByAppendingPathExtension:@"png"]] atomically:YES]) {
		CheckFail(@"%@: could not write the PNG snapshot", name);
		return NO;
	}
	return YES;
}

static BOOL ExportReportPDF(MADMacDocument *document, RptqQuery *query,
							NSString *directory, NSString *name) {
	id<MADReportExporting> exporter = [[MADReportExporterPDF alloc] init];
	NSString *pdfPath = [directory stringByAppendingPathComponent:
						 [name stringByAppendingString:@"-report.pdf"]];
	NSError *error = nil;
	BOOL ok = [exporter exportDocument:document.headlessDocument
								 query:query
								 toURL:[NSURL fileURLWithPath:pdfPath]
							   options:MADReportExportOptionsNone
								 error:&error];
	if (!ok) {
		CheckFail(@"%@ report PDF export: %@", name, error.localizedDescription ?: @"(no message)");
		return NO;
	}
	PDFDocument *pdf = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:pdfPath]];
	if (pdf == nil || pdf.pageCount == 0) {
		CheckFail(@"%@ exported an empty or unreadable PDF", name);
		return NO;
	}
	CheckPass(@"%@ exported PDF (%lu pages)", name, (unsigned long)pdf.pageCount);
	return YES;
}

static MADMacDocument *OpenDocument(NSURL *url, NSString *label) {
	NSError *error = nil;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL:url
																	 ofType:@"com.thomason.mad"
																	  error:&error];
	if (document == nil) {
		CheckFail(@"%@: open: %@", label, error.localizedDescription ?: @"(no message)");
		return nil;
	}
	[document makeWindowControllers];
	MADMacWindowController *wc = document.windowControllers.firstObject;
	[wc.window makeKeyAndOrderFront:nil];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
	return document;
}

static NSUInteger ElementCount(MADMacDocument *document) {
	NSUInteger count = 0;
	for (RptqDocumentSection *section in [document orderedSections]) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			count += row.hasObjects.count;
		}
	}
	return count;
}

static BOOL RefreshViewer(MADMacDocument *document, MADMacViewerViewController *viewer,
						  NSUInteger expectedRows, NSString *label) {
	[viewer setValue:nil forKey:@"lastRefreshError"];
	[viewer refreshReportAction:nil];
	BOOL settled = WaitFor(^BOOL{
		MADDataResult *result = [document resultForQuery:document.selectedQuery];
		return (document.headlessDocument.didRefresh && result != nil) ||
			   viewer.lastRefreshError != nil;
	}, 60.0);
	if (!settled) {
		CheckFail(@"%@: refresh did not settle", label);
		return NO;
	}
	if (viewer.lastRefreshError != nil) {
		CheckFail(@"%@: refresh: %@", label, viewer.lastRefreshError.description);
		return NO;
	}
	MADDataResult *result = [document resultForQuery:document.selectedQuery];
	NSUInteger rows = result.numberOfRows;
	BOOL ok = rows == expectedRows;
	CheckVerify([NSString stringWithFormat:@"%@ refreshed: %lu rows", label, (unsigned long)rows],
				ok, [NSString stringWithFormat:@"expected %lu", (unsigned long)expectedRows]);
	return ok;
}

static RptqQuery *FindQuery(MADMacDocument *document, NSString *name) {
	for (RptqQuery *query in [document allQueries]) {
		if ([query.name isEqualToString:name]) return query;
	}
	return nil;
}

static BOOL CheckFamily(NSURL *url, NSString *label, NSString *shortName, NSUInteger rows,
						NSUInteger minQueries, NSString *childName,
						NSString *screenshots, NSString *exports) {
	MADMacDocument *document = OpenDocument(url, label);
	if (document == nil) return NO;
	MADMacWindowController *wc = document.windowControllers.firstObject;
	BOOL ok = YES;
	if (!document.isComposed || [document allQueries].count < minQueries || document.rootQuery == nil) {
		CheckFail(@"%@: composed=%d queries=%lu root=%@", label, document.isComposed,
				  (unsigned long)[document allQueries].count, document.rootQuery.name);
		ok = NO;
	} else {
		CheckPass(@"%@ opened composed: %lu queries, root '%@'",
				  label, (unsigned long)[document allQueries].count, document.rootQuery.name);
	}
	if (wc.nodePickerPopup == nil || wc.nodePickerPopup.numberOfItems != (NSInteger)[document allQueries].count) {
		CheckFail(@"%@: node picker has %ld items for %lu queries", label,
				  (long)wc.nodePickerPopup.numberOfItems, (unsigned long)[document allQueries].count);
		ok = NO;
	} else {
		CheckPass(@"%@ node picker lists %ld nodes", label, (long)wc.nodePickerPopup.numberOfItems);
	}
	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
	MADMacDesignerViewController *designer = wc.designerViewController;
	NSUInteger rootElements = ElementCount(document);
	if (designer.displayedQueryFields.count == 0 || rootElements == 0) {
		CheckFail(@"%@ root Designer: %lu fields, %lu layout elements", label,
				  (unsigned long)designer.displayedQueryFields.count, (unsigned long)rootElements);
		ok = NO;
	} else {
		CheckPass(@"%@ root Designer: %lu fields, %lu layout elements",
				  label, (unsigned long)designer.displayedQueryFields.count, (unsigned long)rootElements);
	}
	WriteSnapshots(wc.window, screenshots, [shortName stringByAppendingString:@"-designer-root"]);

	RptqQuery *root = document.rootQuery;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	MADMacViewerViewController *viewer = wc.viewerViewController;
	BOOL refreshed = RefreshViewer(document, viewer, rows, label);
	ok = ok && refreshed;
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
	NSUInteger pages = viewer.pdfView.document.pageCount;
	if (pages < 1 || [viewer isShowingRowGrid]) {
		CheckFail(@"%@ root Viewer: %lu pages grid=%d", label, (unsigned long)pages, [viewer isShowingRowGrid]);
		ok = NO;
	} else {
		CheckPass(@"%@ root Viewer rendered %lu pages", label, (unsigned long)pages);
	}
	WriteSnapshots(wc.window, screenshots, [shortName stringByAppendingString:@"-viewer-root"]);
	ok = ExportReportPDF(document, root, exports, shortName) && ok;

	// Select a composing child and show its owner layout; read its retained result.
	if (childName.length > 0) {
		RptqQuery *child = FindQuery(document, childName);
		if (child == nil) {
			CheckFail(@"%@: child '%@' not found", label, childName);
			ok = NO;
		} else {
			// Select through the toolbar node picker exactly as a user does.
			NSInteger pickerIndex = [wc.nodePickerPopup indexOfItemWithTitle:childName];
			if (pickerIndex < 0) {
				for (NSInteger i = 0; i < wc.nodePickerPopup.numberOfItems; i++) {
					id represented = wc.nodePickerPopup.itemArray[(NSUInteger)i].representedObject;
					if (represented == child) { pickerIndex = i; break; }
				}
			}
			if (pickerIndex < 0) {
				CheckFail(@"%@: node picker has no item for '%@'", label, childName);
				ok = NO;
			} else {
				[wc.nodePickerPopup selectItemAtIndex:pickerIndex];
				[wc nodePickerChanged:wc.nodePickerPopup];
				[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
				[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
				BOOL childLayout = document.selectedQuery == child &&
					designer.displayedQueryFields.count > 0 && ElementCount(document) > 0;
				CheckVerify([NSString stringWithFormat:@"%@ child '%@' Designer has its own layout", label, childName],
							childLayout, @"no fields or elements");
				ok = ok && childLayout;
				WriteSnapshots(wc.window, screenshots,
							   [NSString stringWithFormat:@"%@-designer-child", shortName]);
				[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
				[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
				MADDataResult *childResult = document.headlessDocument.nodeResults[@(child.identifier)];
				BOOL childGrid = [viewer isShowingRowGrid];
				if (childResult == nil) {
					CheckFail(@"%@ child '%@' has no retained result", label, childName);
					ok = NO;
				} else if (childGrid) {
					CheckFail(@"%@ child '%@' rendered a grid instead of its layout", label, childName);
					ok = NO;
				} else {
					CheckPass(@"%@ child '%@' layout rendered; retained rows %lu", label, childName,
							  (unsigned long)childResult.numberOfRows);
				}
				WriteSnapshots(wc.window, screenshots,
							   [NSString stringWithFormat:@"%@-viewer-child", shortName]);
				// Return to the Result through the picker too.
				NSInteger rootIndex = [wc.nodePickerPopup indexOfItemWithTitle:
					[wc nodePickerTitleForQuery:root]];
				if (rootIndex < 0) {
					for (NSInteger i = 0; i < wc.nodePickerPopup.numberOfItems; i++) {
						if (wc.nodePickerPopup.itemArray[(NSUInteger)i].representedObject == root) {
							rootIndex = i; break;
						}
					}
				}
				if (rootIndex >= 0) {
					[wc.nodePickerPopup selectItemAtIndex:rootIndex];
					[wc nodePickerChanged:wc.nodePickerPopup];
				} else {
					document.selectedQuery = root;
				}
			}
		}
	}
	return ok;
}

static BOOL CheckSaveCopyAndReopen(NSURL *samplesDirectory, NSString *screenshots, NSString *exports) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *tempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
						  [NSString stringWithFormat:@"mad-payroll-copy-%@", NSUUID.UUID.UUIDString]];
	NSURL *tempRootURL = [NSURL fileURLWithPath:tempRoot isDirectory:YES];
	NSURL *copyDirectory = [tempRootURL URLByAppendingPathComponent:@"Payroll" isDirectory:YES];
	NSError *error = nil;
	[fm createDirectoryAtURL:tempRootURL withIntermediateDirectories:YES attributes:nil error:&error];
	if (![fm copyItemAtURL:samplesDirectory toURL:copyDirectory error:&error]) {
		CheckFail(@"could not copy payroll folder outside repo: %@", error.localizedDescription);
		[fm removeItemAtURL:tempRootURL error:NULL];
		return NO;
	}
	NSURL *flagship = [copyDirectory URLByAppendingPathComponent:@"Payroll Allocation by Region.mad"];
	MADMacDocument *document = OpenDocument(flagship, @"copied Payroll Allocation by Region.mad");
	if (document == nil) {
		[fm removeItemAtURL:tempRootURL error:NULL];
		return NO;
	}
	MADMacWindowController *wc = document.windowControllers.firstObject;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	BOOL refreshed = RefreshViewer(document, wc.viewerViewController, 1000,
								   @"copied portable folder flagship");
	WriteSnapshots(wc.window, screenshots, @"portable-folder-viewer");

	NSURL *saved = [copyDirectory URLByAppendingPathComponent:@"Saved-Payroll Allocation.mad"];
	NSError *saveError = nil;
	BOOL savedOK = [document writeToURL:saved
								 ofType:@"com.thomason.mad"
					   forSaveOperation:NSSaveOperation
					originalContentsURL:flagship
								  error:&saveError];
	CheckVerify(@"saved a copy of the copied flagship", savedOK, saveError.localizedDescription);
	if (savedOK) {
		MADMacDocument *reopened = OpenDocument(saved, @"reopened saved flagship");
		BOOL reopenedOK = NO;
		if (reopened != nil) {
			MADMacWindowController *reopenedWC = reopened.windowControllers.firstObject;
			[reopenedWC switchToWorkspaceTab:MADMacWorkspaceTabViewer];
			reopenedOK = RefreshViewer(reopened, reopenedWC.viewerViewController, 1000,
										@"reopened saved flagship") &&
				reopened.isComposed && [reopened allQueries].count == 7;
			[reopenedWC switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
			[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
			reopenedOK = reopenedOK && ElementCount(reopened) > 0;
			CheckVerify(@"reopened saved flagship kept composition and layout", reopenedOK, @"");
			WriteSnapshots(reopenedWC.window, screenshots, @"reopened-flagship-viewer");
		}
		savedOK = savedOK && reopenedOK;
	}
	NSError *cleanupError = nil;
	if (![fm removeItemAtURL:tempRootURL error:&cleanupError]) {
		CheckFail(@"could not remove temporary copied sample folder: %@", cleanupError.localizedDescription);
		return NO;
	}
	return refreshed && savedOK;
}

int main(int argc, const char *argv[]) {
	@autoreleasepool {
		if (argc < 4) {
			fprintf(stderr, "usage: MADPayrollAppCheck <samples-dir> <screenshots-dir> <exports-dir>\n");
			return 2;
		}
		[NSApplication sharedApplication];
		[NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
		sChecks = [NSMutableArray array];
		NSURL *samples = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];
		NSString *screenshots = [NSString stringWithUTF8String:argv[2]];
		NSString *exports = [NSString stringWithUTF8String:argv[3]];
		NSFileManager *fm = [NSFileManager defaultManager];
		[fm createDirectoryAtPath:screenshots withIntermediateDirectories:YES attributes:nil error:NULL];
		[fm createDirectoryAtPath:exports withIntermediateDirectories:YES attributes:nil error:NULL];

		struct { const char *file; const char *label; const char *shortName; NSUInteger rows; NSUInteger minQueries; const char *child; } families[] = {
			{ "Payroll Allocation by Region.mad", "Payroll Allocation by Region", "flagship", 1000, 7, "Regional staff directory" },
			{ "Payroll Control Statement.mad", "Payroll Control Statement", "control", 1000, 8, "Payroll detail branch" },
			{ "Payroll Exceptions.mad", "Payroll Exceptions", "exceptions", 1000, 7, "Employee payroll" },
			{ "Regional Budget Review.mad", "Regional Budget Review", "budget", 1000, 10, "Period-labelled allocation" },
		};
		BOOL allOK = YES;
		for (size_t i = 0; i < sizeof(families) / sizeof(families[0]); i++) {
			NSURL *url = [samples URLByAppendingPathComponent:[NSString stringWithUTF8String:families[i].file]];
			BOOL ok = CheckFamily(url,
								  [NSString stringWithUTF8String:families[i].label],
								  [NSString stringWithUTF8String:families[i].shortName],
								  families[i].rows, families[i].minQueries,
								  [NSString stringWithUTF8String:families[i].child],
								  screenshots, exports);
			allOK = allOK && ok;
		}
		allOK = CheckSaveCopyAndReopen(samples, screenshots, exports) && allOK;
		NSDictionary *summary = @{ @"ok": @(allOK && sFailures == 0), @"failures": @(sFailures),
								   @"checks": sChecks,
								   @"date": [[NSISO8601DateFormatter new] stringFromDate:[NSDate date]] };
		NSData *data = [NSJSONSerialization dataWithJSONObject:summary options:NSJSONWritingPrettyPrinted error:NULL];
		[data writeToFile:[exports stringByAppendingPathComponent:@"appcheck-result.json"] atomically:YES];
		printf("APPCHECK %s failures=%d\n", (allOK && sFailures == 0) ? "PASS" : "FAIL", sFailures);
		return (allOK && sFailures == 0) ? 0 : 1;
	}
}
