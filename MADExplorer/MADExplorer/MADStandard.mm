//
//  MADStandard.mm
//  MADExplorer
//
//  Created by Michael Thomason on 6/20/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADStandard.h"
#import <Foundation/NSBundle.h>
#import <Foundation/NSLocale.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSNumberFormatter.h>
#import <Foundation/NSString.h>
#include <dispatch/dispatch.h>
#include <string>
#include <cmath>

@implementation MADStandard

+ (NSString *)standardStringForDouble:(double)d {
	std::string d_str = std::to_string(d);
	const char *c_str = d_str.c_str();
	id result = [[NSString alloc] initWithUTF8String: c_str];
	return result;
}

+ (NSString *)standardStringForUnsignedLong:(unsigned long)ul {
	std::string d_str = std::to_string(ul);
	const char *c_str = d_str.c_str();
	id result = [[NSString alloc] initWithUTF8String: c_str];
	return result;
}

+ (NSString *)standardStringForFileSize:(unsigned long long)filesize {
	// The explorer configures every visible cell with this, and creating an
	// NSNumberFormatter per cell is the expensive part.  Cache one per locale
	// for the process; the caller is the main thread (cell configuration).
	static NSMutableDictionary<NSString *, NSNumberFormatter *> *formatters;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		formatters = [[NSMutableDictionary alloc] init];
	});
	NSLocale *locale = [NSLocale currentLocale];
	NSString *key = locale.localeIdentifier ?: @"";
	NSNumberFormatter *formatter = formatters[key];
	if (formatter == nil) {
		formatter = [[NSNumberFormatter alloc] init];
		formatter.locale = locale;
		formatter.numberStyle = NSNumberFormatterDecimalStyle;
		formatter.minimumFractionDigits = 3;
		formatter.maximumFractionDigits = 3;
		formatters[key] = formatter;
	}
	// The explicit cast is intentional: file sizes stay far below 2^53.
	double megabytes = round(((double)filesize / 1000000.0) * 1000.0) / 1000.0;
	NSString *number = [formatter stringFromNumber:@(megabytes)];
	return [[NSString alloc] initWithFormat:
		NSLocalizedString(@"%@ MB", @"File size in megabytes; %@ is the formatted number."),
		number];
}

@end
