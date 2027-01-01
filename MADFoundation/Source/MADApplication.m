//
//  MADApplication.m
//  MADFoundation
//
//  Created by Michael Thomason on 9/23/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADApplication.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSString.h>

@implementation MADApplication

+ (NSString *)groupIdentifier {
#if DEBUG
	return @"group.everydayapps.mad.local";
#else
	return @"group.everydayapps.mad";
#endif
}

+ (NSString *)ubiquityIdentifier {
	NSDictionary<NSString *,id> *madInfoDictionary = [[NSBundle mainBundle] infoDictionary];
	NSDictionary *ubiquitousContainers = madInfoDictionary[@"NSUbiquitousContainers"];
	NSArray<NSString *> *ubiquitousContainersKeys = [ubiquitousContainers allKeys];
	return [ubiquitousContainersKeys firstObject];
}

@end
