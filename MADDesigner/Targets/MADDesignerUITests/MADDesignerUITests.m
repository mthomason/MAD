//
//  MADDesignerUITests.m
//  MADDesignerUITests
//
//  Created by Michael Thomason on 3/15/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

// The XCUITest runner in this environment sees an empty accessibility tree for the
// app (every query, down to app.debugDescription, reports no elements), so no UI
// assertion can pass here.  The simulator exercise -- open a sample, walk the three
// tabs -- is driven instead with the app's launch arguments (see AppDelegate.m:
// -UITestOpenSample and -UITestSelectTab) and verified by screenshot.  See docs/project/registers/BUGS.md,
// "Test infrastructure".

#import <XCTest/XCTest.h>

@interface MADDesignerUITests : XCTestCase

@end

@implementation MADDesignerUITests

- (void)setUp {
	[super setUp];
	self.continueAfterFailure = NO;
}

- (void)testExample {
	// Intentionally empty; see the file comment.
}

- (void)attachScreenshotNamed:(NSString *)name {
	XCTAttachment *attachment = [XCTAttachment attachmentWithScreenshot:[XCUIScreen.mainScreen screenshot]];
	attachment.name = name;
	attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
	[self addAttachment:attachment];
}

/// Drives real coordinate gestures on the sample report in the Designer: double
/// tap zoom cycling, pinch, outer document pan, nested section pan and element
/// tap/drag.  The environment's XCUITest accessibility tree is empty (see the
/// header comment), so coordinate gestures and screenshots/video are the
/// evidence; no assertion depends on an accessibility query.
- (void)testDesignerNestedScrollingZoomAndElementGestures {
	XCUIApplication *app = [[XCUIApplication alloc] init];
	app.launchArguments = @[@"-UITestOpenSample", @"London", @"-UITestSelectTab", @"Designer"];
	[app launch];
	[NSThread sleepForTimeInterval:2.0];
	XCUIElement *dontAllow = app.alerts.buttons[@"Don’t Allow"];
	if (dontAllow.exists) {
		[dontAllow tap];
	} else {
		XCUIApplication *springboard = [[XCUIApplication alloc] initWithBundleIdentifier:@"com.apple.springboard"];
		XCUIElement *systemDeny = springboard.buttons[@"Don’t Allow"];
		if (systemDeny.exists) [systemDeny tap];
	}
	[NSThread sleepForTimeInterval:13.0];
	XCTAssertEqual(app.state, XCUIApplicationStateRunningForeground);
	[self attachScreenshotNamed:@"designer-01-open"];

	XCUICoordinate *clear = [app coordinateWithNormalizedOffset:CGVectorMake(0.92, 0.78)];
	[clear doubleTap];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"designer-02-double-tap-zoom"];

	[app pinchWithScale:2.0 velocity:1.0];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"designer-03-pinch"];

	XCUICoordinate *outerStart = [app coordinateWithNormalizedOffset:CGVectorMake(0.94, 0.80)];
	XCUICoordinate *outerEnd = [app coordinateWithNormalizedOffset:CGVectorMake(0.94, 0.25)];
	[outerStart pressForDuration:0.05 thenDragToCoordinate:outerEnd];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"designer-04-outer-pan"];

	XCUICoordinate *sectionStart = [app coordinateWithNormalizedOffset:CGVectorMake(0.5, 0.78)];
	XCUICoordinate *sectionEnd = [app coordinateWithNormalizedOffset:CGVectorMake(0.5, 0.30)];
	[sectionStart pressForDuration:0.05 thenDragToCoordinate:sectionEnd];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"designer-05-section-pan"];

	XCUICoordinate *element = [app coordinateWithNormalizedOffset:CGVectorMake(0.45, 0.42)];
	[element tap];
	[NSThread sleepForTimeInterval:0.5];
	[self attachScreenshotNamed:@"designer-06-element-select"];
	[element pressForDuration:0.1 thenDragToCoordinate:[app coordinateWithNormalizedOffset:CGVectorMake(0.58, 0.48)]];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"designer-07-element-drag"];

	[clear doubleTap];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"designer-08-double-tap-cycle"];
}


/// Actual coordinate-driven Viewer scrub on a staged sample specified by the
/// owner-private environment variable.  Skipped when no sample is requested.
- (void)testViewerCoordinateScrubStagedDocument {
	NSString *sample = NSProcessInfo.processInfo.environment[@"MAD_UX3_VIEWER_SCRUB_SAMPLE"];
	if (sample.length == 0) {
		XCTSkip(@"Set MAD_UX3_VIEWER_SCRUB_SAMPLE to a staged sample name.");
	}
	XCUIApplication *app = [[XCUIApplication alloc] init];
	app.launchArguments = @[@"-UITestOpenSample", sample, @"-UITestSelectTab", @"Viewer"];
	[app launch];
	[NSThread sleepForTimeInterval:2.0];
	XCUIElement *dontAllow = app.alerts.buttons[@"Don’t Allow"];
	if (dontAllow.exists) {
		[dontAllow tap];
	} else {
		XCUIApplication *springboard = [[XCUIApplication alloc] initWithBundleIdentifier:@"com.apple.springboard"];
		XCUIElement *systemDeny = springboard.buttons[@"Don’t Allow"];
		if (systemDeny.exists) [systemDeny tap];
	}
	[NSThread sleepForTimeInterval:12.0];
	XCTAssertEqual(app.state, XCUIApplicationStateRunningForeground);
	[self attachScreenshotNamed:@"viewer-scrub-01-open"];

	// The production right-edge scrubber occupies the 44-point strip at the
	// trailing edge.  Drag down from the upper track toward the lower track.
	XCUICoordinate *downStart = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.30)];
	XCUICoordinate *downEnd = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.68)];
	[downStart pressForDuration:0.05 thenDragToCoordinate:downEnd];
	[NSThread sleepForTimeInterval:0.12];
	[self attachScreenshotNamed:@"viewer-scrub-02-down"];
	[NSThread sleepForTimeInterval:1.2];
	[self attachScreenshotNamed:@"viewer-scrub-03-down-settled"];

	// Reverse direction: drag upward from the lower track toward the upper track.
	XCUICoordinate *upStart = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.64)];
	XCUICoordinate *upEnd = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.36)];
	[upStart pressForDuration:0.05 thenDragToCoordinate:upEnd];
	[NSThread sleepForTimeInterval:0.12];
	[self attachScreenshotNamed:@"viewer-scrub-04-up"];
	[NSThread sleepForTimeInterval:1.2];
	[self attachScreenshotNamed:@"viewer-scrub-05-up-settled"];
}

/// Stage 3E.3B Viewer acceptance on a synthetic ordinary report. Skipped unless a
/// sample name is supplied; refreshes through the existing hook, then verifies
/// visible page refresh, vertical page scroll, reopen, pinch zoom, and right-edge
/// scrub with actual coordinate gestures and screenshots.
- (void)testViewerStagedSyntheticReportRefreshScrollZoomAndScrub {
	NSString *sample = NSProcessInfo.processInfo.environment[@"MAD_3E3B_VIEWER_SAMPLE"];
	if (sample.length == 0) {
		XCTSkip(@"Set MAD_3E3B_VIEWER_SAMPLE to a staged synthetic sample name.");
	}
	XCUIApplication *app = [[XCUIApplication alloc] init];
	app.launchArguments = @[@"-UITestOpenSample", sample, @"-UITestSelectTab", @"Viewer", @"-UITestRefresh"];
	[app launch];
	[NSThread sleepForTimeInterval:2.0];
	XCUIElement *dontAllow = app.alerts.buttons[@"Don’t Allow"];
	if (dontAllow.exists) {
		[dontAllow tap];
	} else {
		XCUIApplication *springboard = [[XCUIApplication alloc] initWithBundleIdentifier:@"com.apple.springboard"];
		XCUIElement *systemDeny = springboard.buttons[@"Don’t Allow"];
		if (systemDeny.exists) [systemDeny tap];
	}
	[NSThread sleepForTimeInterval:30.0];
	XCTAssertEqual(app.state, XCUIApplicationStateRunningForeground);
	[self attachScreenshotNamed:@"viewer-synthetic-01-refreshed"];

	// Scroll the visible page to its bottom to reveal the report-footer total.
	XCUICoordinate *scrollStart = [app coordinateWithNormalizedOffset:CGVectorMake(0.5, 0.72)];
	XCUICoordinate *scrollEnd = [app coordinateWithNormalizedOffset:CGVectorMake(0.5, 0.24)];
	[scrollStart pressForDuration:0.05 thenDragToCoordinate:scrollEnd];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"viewer-synthetic-02-scrolled-bottom"];

	// Reopen without refresh; the published cache must display the saved report.
	[app terminate];
	app.launchArguments = @[@"-UITestOpenSample", sample, @"-UITestSelectTab", @"Viewer"];
	[app launch];
	[NSThread sleepForTimeInterval:2.0];
	dontAllow = app.alerts.buttons[@"Don’t Allow"];
	if (dontAllow.exists) {
		[dontAllow tap];
	} else {
		XCUIApplication *springboard = [[XCUIApplication alloc] initWithBundleIdentifier:@"com.apple.springboard"];
		XCUIElement *systemDeny = springboard.buttons[@"Don’t Allow"];
		if (systemDeny.exists) [systemDeny tap];
	}
	[NSThread sleepForTimeInterval:12.0];
	XCTAssertEqual(app.state, XCUIApplicationStateRunningForeground);
	[self attachScreenshotNamed:@"viewer-synthetic-03-reopened"];

	// Right-edge scrubber to a later page and back toward the start while the
	// replacement page is still unzoomed and at its top.
	XCUICoordinate *downStart = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.28)];
	XCUICoordinate *downEnd = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.68)];
	[downStart pressForDuration:0.05 thenDragToCoordinate:downEnd];
	[NSThread sleepForTimeInterval:1.4];
	[self attachScreenshotNamed:@"viewer-synthetic-04-scrubbed-later-page"];
	XCUICoordinate *upStart = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.64)];
	XCUICoordinate *upEnd = [app coordinateWithNormalizedOffset:CGVectorMake(0.955, 0.30)];
	[upStart pressForDuration:0.05 thenDragToCoordinate:upEnd];
	[NSThread sleepForTimeInterval:1.4];
	[self attachScreenshotNamed:@"viewer-synthetic-05-scrubbed-back"];

	[app pinchWithScale:2.0 velocity:1.0];
	[NSThread sleepForTimeInterval:1.0];
	[self attachScreenshotNamed:@"viewer-synthetic-06-zoomed"];
	[app pinchWithScale:0.5 velocity:-1.0];
	[NSThread sleepForTimeInterval:0.8];
}
@end
