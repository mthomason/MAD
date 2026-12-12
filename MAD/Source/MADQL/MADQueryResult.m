//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQueryResult.m
//  MAD
//

#import "MADQueryResult.h"

NSString *MADQueryValueTypeName(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger:	return @"Integer";
		case MADQueryValueKindNumber:	return @"Number";
		case MADQueryValueKindText:		return @"String";
		case MADQueryValueKindBoolean:	return @"Boolean";
		case MADQueryValueKindDate:		return @"Date";
		case MADQueryValueKindTime:		return @"Time";
		case MADQueryValueKindTimestamp:return @"Timestamp";
		case MADQueryValueKindBinary:	return @"Binary";
		case MADQueryValueKindNull:		return @"Null";
		case MADQueryValueKindUnknown:	break;
	}
	return @"Unknown";
}

NSString *MADQueryValueEncodingName(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger:	return @"number";
		case MADQueryValueKindNumber:	return @"decimal-string";
		case MADQueryValueKindBoolean:	return @"boolean";
		case MADQueryValueKindBinary:	return @"base64";
		case MADQueryValueKindNull:		return @"string";
		case MADQueryValueKindText:
		case MADQueryValueKindDate:
		case MADQueryValueKindTime:
		case MADQueryValueKindTimestamp:
		case MADQueryValueKindUnknown:	break;
	}
	return @"string";
}

/// The largest integer a JSON consumer can hold exactly in a double.
static const long long MADQuerySafeIntegerLimit = 9007199254740992LL;

@implementation MADQueryColumn

- (instancetype)initWithKey:(NSString *)key name:(NSString *)name kind:(MADQueryValueKind)kind {
	if (self = [super init]) {
		_key = [key copy];
		_name = [(name.length > 0 ? name : key) copy];
		_kind = kind;
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (NSString *)typeName { return MADQueryValueTypeName(self.kind); }
- (NSString *)encoding { return MADQueryValueEncodingName(self.kind); }

- (id)machineValueForValue:(id)value {
	if (value == nil || [value isKindOfClass:[NSNull class]]) return [NSNull null];

	switch (self.kind) {
		case MADQueryValueKindInteger: {
			if (![value isKindOfClass:[NSNumber class]]) return [value description];
			long long integer = [(NSNumber *)value longLongValue];
			if (integer > MADQuerySafeIntegerLimit || integer < -MADQuerySafeIntegerLimit) {
				return [NSString stringWithFormat:@"%lld", integer];
			}
			return @(integer);
		}
		case MADQueryValueKindNumber: {
			if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value stringValue];
			return [value description];
		}
		case MADQueryValueKindBoolean:
			return @([(NSNumber *)value boolValue]);
		case MADQueryValueKindBinary:
			if ([value isKindOfClass:[NSData class]]) return value;
			if ([value isKindOfClass:[NSString class]]) {
				return [(NSString *)value dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
			}
			return [NSData data];
		case MADQueryValueKindNull:
			return [NSNull null];
		case MADQueryValueKindText:
		case MADQueryValueKindDate:
		case MADQueryValueKindTime:
		case MADQueryValueKindTimestamp:
		case MADQueryValueKindUnknown:
			if ([value isKindOfClass:[NSString class]]) return value;
			if ([value isKindOfClass:[NSDate class]]) return [value description];
			return [value description];
	}
	return value;
}

@end

@implementation MADQueryResult

- (instancetype)initWithColumns:(NSArray<MADQueryColumn *> *)columns
						   rows:(NSArray<NSArray *> *)rows
					   rowCount:(NSUInteger)rowCount
					  truncated:(BOOL)truncated {
	if (self = [super init]) {
		_columns = [columns copy];
		_rows = [rows copy];
		_rowCount = rowCount;
		_truncated = truncated;
	}
	return self;
}

- (NSUInteger)returned { return self.rows.count; }

- (NSUInteger)indexOfColumnWithKey:(NSString *)key {
	NSUInteger index = 0;
	for (MADQueryColumn *column in self.columns) {
		if ([column.key isEqualToString:key]) return index;
		index++;
	}
	return NSNotFound;
}

@end
