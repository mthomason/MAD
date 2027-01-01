//
//  MADApplication.h
//  MADFoundation
//
//  Created by Michael Thomason on 9/23/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Stable application identity only.  The UIApplicationDelegate surface and
//  the product-identity checks live in the UIKit app targets
//  (MADDesigner/Source/MADApplication+UIKit.h); MADFoundation is the lowest
//  framework and carries no UIKit/AppKit dependency for this type.
//

#ifndef MAD_MADFoundation_MADApplication_h
#define MAD_MADFoundation_MADApplication_h

#import <Foundation/NSObject.h>
#import <Foundation/NSString.h>

@interface MADApplication : NSObject

+ (NSString *)groupIdentifier;
+ (NSString *)ubiquityIdentifier;

@end

#endif
