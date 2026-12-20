//
//  MADQueryCacheSelectRowId.m
//  MAD
//
//  Created by Michael Thomason on 5/20/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADQueryCacheSelectRowId.h"
#import <Foundation/NSArray.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSValue.h>
#include <limits.h>
#include <stdint.h>
#import <MADAPI/MADQueryType.h>
#import <MADSqlite3/MADQuerySelectParameters.h>

@implementation MADQueryCacheSelectRowId {
	NSString *_sql;
}

// Row ids are signed 64-bit values.  Callers pass them as NSUInteger, so recover
// the signed SQLite value without depending on `long` (32-bit on Windows) or on
// implementation-defined unsigned-to-signed narrowing.
static long long MADSelectRowIdSignedValue(NSNumber *rowID) {
	uint64_t bits = rowID != nil ? rowID.unsignedLongLongValue : 0;
	if (bits <= (uint64_t)LLONG_MAX) return (long long)bits;
	return -1 - (long long)(~bits);
}

- (instancetype)initWithObject:(id)object {
	if (self = [super initWithObject:object]) {

		NSAssert([object isKindOfClass:[NSDictionary class]],
				 @"%@ expects NSDictionary.", NSStringFromClass([self class]));

		NSNumber *key = [[NSNumber alloc] initWithShort: MADQuerySelectFieldKeys];
		NSNumber *keyRowId = [[NSNumber alloc] initWithShort: MADQuerySelectRowId];
		NSNumber *keyTableName = [[NSNumber alloc] initWithShort: MADQuerySelectTableName];

		NSArray *columnKeys = object[key];

		// Project rowid explicitly as the final column so the reader can take it
		// from a validated position with sqlite3_column_int64; an empty key list
		// projects only rowid.
		NSString *columnNames = columnKeys.count > 0
			? [NSString stringWithFormat:@"%@, rowid", [columnKeys componentsJoinedByString:@", "]]
			: @"rowid";
		long long rowID = MADSelectRowIdSignedValue(object[keyRowId]);
		NSString *sql = [[NSString alloc] initWithFormat:@"SELECT %@ FROM %@ WHERE rowid = %lld",
						 columnNames, object[keyTableName], rowID];
		_sql = sql;
	}
	return self;
}

- (NSString *)getSql:(NSError * __autoreleasing *)error {
	return _sql;
}

- (MADQueryType)type {
	return MADQueryTypeCacheSelectRowId;
}

@end
