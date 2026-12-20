//
//  MADQuery+Sqlite3.m
//  MAD
//
//  Created by Michael on 8/29/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADQuery+Sqlite3.h"

#import <Foundation/NSString.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSSortDescriptor.h>
#import <Foundation/NSException.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSValue.h>
#include <limits.h>
#include <stdint.h>

#import <MADFoundation/MADDataColumn.h>
#import <MADAPI/MADDatabaseDataBinding.h>

#import <MADSqlite3/MADDatabaseSqlite3.h>   //FIXME: Should only be included in Cache subset
#import <MADFoundation/madlog.h>
@implementation MADQuery (Sqlite3)

- (NSString *)orderByClauseWithSortDescriptors:(NSArray <NSSortDescriptor *> *)sortDescriptors {
	NSMutableString *sql = [[NSMutableString alloc] initWithString:@""];
	if (sortDescriptors.count > 0) {
		[sql appendString:@" ORDER BY "];

		NSUInteger sortCounter = 0;
		
		for (NSSortDescriptor *sortDescriptor in sortDescriptors) {
			if (sortCounter != 0) [sql appendString:@", "];

			MADDataColumn *dataColumn = nil;
			if ([self conformsToProtocol:@protocol(MADQueryColumnsProtocol)]) {
				if (((MADQuery <MADQueryColumnsProtocol> *)self).columns != nil) {
					NSString *key = sortDescriptor.key;
					if (key != nil) {
						dataColumn = ((MADQuery <MADQueryColumnsProtocol> *)self).columns[key];
					}
				}
			}
			NSAssert(dataColumn != nil, @"Need to know column types at %s", __PRETTY_FUNCTION__);
			NSString *sortDirection = [MADDatabaseSqlite3 sortDescriptionForColumnType: dataColumn.type
																			 ascending: sortDescriptor.ascending];
			[sql appendFormat:@"%@ %@", sortDescriptor.key, sortDirection];
			sortCounter++;
		}
	}
	return sql;
}

- (NSString *)whereClauseWithParameters:(NSArray <NSDictionary *> *)whereClause {
	NSMutableString *sql = [[NSMutableString alloc] initWithString:@""];
	if (whereClause.count > 0) {
		NSUInteger counter = 0, counterBinings = 0;
		for (NSDictionary *condition in whereClause) {
			[sql appendString: (counter == 0) ? @" WHERE " : @" AND "];
			NSString *columnHandle = condition[@"c"];
			id columnValue = condition[@"v"];
			// SQL equality against NULL is never true, so a NULL group key (or
			// NULL predicate operand) must be tested with IS NULL instead of
			// binding the value to "= ?".
			if (columnValue == nil || columnValue == [NSNull null]) {
				[sql appendFormat:@"%@ IS NULL", columnHandle];
				counter++;
				continue;
			}
			MADDataType columnType = [self columnTypeForColumnHandle:columnHandle];
			MADDatabaseDataBinding *databinding =
				[[MADDatabaseDataBinding alloc] initWithDataType: columnType
													fieldIndex: counterBinings
														 value: columnValue];
			if ([self conformsToProtocol:@protocol(MADQueryDataBindingProtocol)]) {
				[((MADQuery <MADQueryDataBindingProtocol> *)self).binaryBindings addObject:databinding];
			}
			// Group-scoped predicates must use the same equality the report formatter
			// and the cache index use for the key's declared type: LSASC for text
			// (case/accent folding), MAD_DECIMAL for exact decimals.  Plain "=" is
			// SQLite's binary collation and omits rows whose spelling folds into the
			// displayed group (docs/project/registers/BUGS.md, BUG-053).
			NSString *collation = [MADDatabaseSqlite3 collationForColumnType: columnType];
			if (collation.length > 0) {
				[sql appendFormat:@"%@ %@ = ?", columnHandle, collation];
			} else {
				[sql appendFormat:@"%@ = ?", columnHandle];
			}
			counterBinings++;
			counter++;
		}
	}
	return sql;
}

// Row ids are signed 64-bit values passed as NSUInteger; print the signed value
// with a 64-bit format so Windows (32-bit long) cannot truncate it.
static long long MADQuerySignedRowId(NSNumber *rowID) {
	uint64_t bits = rowID != nil ? rowID.unsignedLongLongValue : 0;
	if (bits <= (uint64_t)LLONG_MAX) return (long long)bits;
	return -1 - (long long)(~bits);
}

- (NSString *)whereClauseWithRowIds:(NSArray <NSNumber *> *)rowids {
	NSMutableString *sql = [[NSMutableString alloc] initWithString:@""];
	BOOL firstTime = YES;
	if (rowids.count > 0) {
		for (NSNumber *rowido in rowids) {
			[sql appendString: firstTime == NO ? @" OR " : @" WHERE "];
			[sql appendFormat:@"rowid = %lld", MADQuerySignedRowId(rowido)];
			firstTime = NO;
		}
	} else {
		[sql setString:@" WHERE rowid = -1 "];
	}
	return sql;
}

- (MADDataType)columnTypeForColumnHandle:(NSString *)columnHandle {
	MADDataColumn *column;
	if ([self conformsToProtocol:@protocol(MADQueryColumnsProtocol)]) {
		column = ((id <MADQueryColumnsProtocol>)self).columns[columnHandle];
	} else {
		os_log_error(GetSqlite3Log(), "No column handle for: %@", columnHandle);
	}
	return column != nil ? column.type : 0;
}

@end
