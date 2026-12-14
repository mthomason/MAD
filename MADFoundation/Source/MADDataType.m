//
//  MADDataType.m
//  MAD
//
//  Created by Michael Thomason on 3/31/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/NSData+Comparison.h>
#import <MADFoundation/NSString+Comparison.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>
#include <string.h>

BOOL MADNumberIsBoolean(NSNumber *number) {
	if (![number isKindOfClass: [NSNumber class]]) return NO;
	const char *type = number.objCType;
	if (type == NULL) return NO;
	if (strcmp(type, "c") == 0 || strcmp(type, "C") == 0 || strcmp(type, "B") == 0) {
		return YES;
	}
	if (strcmp(type, @encode(BOOL)) == 0) {
		NSString *className = NSStringFromClass([number class]);
		return [className isEqualToString: @"NSBoolNumber"] ||
			   [className isEqualToString: @"__NSCFBoolean"] ||
			   [className isEqualToString: @"GSBoolNumber"];
	}
	return NO;
}

//  The comparison selector for a sort or group level.  The cache's sort
//  descriptors carry it and the in-memory tables sort by it; the report
//  formatter compares group keys directly from the level's MADDataType
//  (MADReportFormatter +compareValue:withValue:forDataType:), which must agree
//  with the collation the cache's ORDER BY picks
//  (+[MADDatabaseSqlite3 sortDescriptionForColumnType:ascending:]).  A string
//  level compares through the defined order (NSString+Comparison.h), the one
//  comparison the three sites share.
SEL MADDataTypeSelectorForSorting(MADDataType dataType) {
	switch (dataType) {
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeGeometry:
		case MADDataTypeImage:
		case MADDataTypeSet:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
		case MADDataTypeYear:
		case MADDataTypeUnknown:
			//NSAssert(NO, @"Not implemented: selectorForSorted in MADDatabaseField.");
		case MADDataTypeBit:
		case MADDataTypeFloat:
		case MADDataTypeInteger:
		case MADDataTypeNumber:
			return @selector(compare:);
			break;
			
		case MADDataTypeBlob:
			return @selector(compareData:);
			break;
			
		case MADDataTypeString:
			return @selector(mad_orderedCompare:);
			break;
			
		default:
			return @selector(compare:);
			break;
	}
}
