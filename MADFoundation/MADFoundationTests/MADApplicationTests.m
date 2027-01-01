//
//  MADApplicationTests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for MADApplication's stable application identity.  The
//  UIApplicationDelegate and product-identity surface moved to the UIKit app
//  targets (MADDesigner/Source/MADApplication+UIKit.h).  The group-URL
//  consumers are covered in MADURLFactoryTests, where the missing entitlement
//  is documented.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADApplication.h>

@interface MADApplicationTests : XCTestCase
@end

@implementation MADApplicationTests

#pragma mark - Identifiers

- (void)testGroupIdentifierMatchesBuildConfiguration {
#if DEBUG
	XCTAssertEqualObjects([MADApplication groupIdentifier], @"group.everydayapps.mad.local");
#else
	XCTAssertEqualObjects([MADApplication groupIdentifier], @"group.everydayapps.mad");
#endif
}

- (void)testUbiquityIdentifierWithoutContainersKey {
	// The test bundle's Info.plist declares no NSUbiquitousContainers, so there is
	// no iCloud container to report.
	XCTAssertNil([MADApplication ubiquityIdentifier]);
}

@end
