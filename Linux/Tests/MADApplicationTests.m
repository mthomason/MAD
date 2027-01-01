//
//  MADApplicationTests.m
//  Linux/Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Ported from MADFoundationTests/MADApplicationTests.m: coverage for
//  MADApplication's stable application identity.  The UIApplicationDelegate
//  and product-identity surface moved to the UIKit app targets
//  (MADDesigner/Source/MADApplication+UIKit.h); the headless framework no
//  longer answers those selectors.
//

#import "MADTestSupport.h"
#import <MADFoundation/MADApplication.h>

#pragma mark - Identifiers

static void testGroupIdentifierMatchesBuildConfiguration(void) {
	// The Linux library target gets -DDEBUG=1 in Debug configurations, so
	// MADApplication.m's #if DEBUG arm is live and the Debug group identifier
	// is what comes back.
	MAD_PASS_EQUAL([MADApplication groupIdentifier], @"group.everydayapps.mad.local",
				   "the Debug build's group identifier");
}

static void testUbiquityIdentifierWithoutContainersKey(void) {
	// The test executable's bundle declares no NSUbiquitousContainers, so there
	// is no iCloud container to report.
	MAD_PASS([MADApplication ubiquityIdentifier] == nil, "no iCloud container to report");
}

MAD_TEST_MAIN("MADApplicationTests",
	MAD_TEST(testGroupIdentifierMatchesBuildConfiguration),
	MAD_TEST(testUbiquityIdentifierWithoutContainersKey));
