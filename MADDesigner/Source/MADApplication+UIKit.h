//
//  MADApplication+UIKit.h
//  MAD Designer
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The application-instance and product-identity helpers for the iOS app
//  targets (MAD Designer and MAD Viewer).  MADFoundation keeps only the stable
//  application identity (+groupIdentifier, +ubiquityIdentifier) and no longer
//  imports UIKit/AppKit; the app owns its UIApplicationDelegate surface.
//

#ifndef MADDesigner_MADApplication_UIKit_h
#define MADDesigner_MADApplication_UIKit_h

#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADApplicationProtocol.h>
#import <UIKit/UIApplication.h>

@interface MADApplication (MADCompatUIKit)

+ (id <UIApplicationDelegate, MADApplicationProtocol>)AppDelegate;

+ (BOOL)isMADDesigner;
+ (BOOL)isMADViewer;

@end

#endif /* MADDesigner_MADApplication_UIKit_h */
