//
//  MADAlignment.m
//  MAD
//
//  Created by Michael on 2/2/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADAlignment.h"
#import <Foundation/NSCoder.h>
#include <string.h>

static const NSInteger MADAlignmentCodingVersion = 1;

static MADHorizontalAlignment MADHorizontalAlignmentFromCoded(NSInteger value) {
	if (value < MADHorizontalAlignmentUnknown || value > MADHorizontalAlignmentNatrual) {
		return MADHorizontalAlignmentUnknown;
	}
	return (MADHorizontalAlignment)value;
}

static MADVerticalAlignment MADVerticalAlignmentFromCoded(NSInteger value) {
	if (value < MADVerticalAlignmentUnknown || value > MADVerticalAlignmentBottom) {
		return MADVerticalAlignmentUnknown;
	}
	return (MADVerticalAlignment)value;
}

@implementation MADAlignment {
	MADAlignment_t _alignment;
}

+ (BOOL)supportsSecureCoding { return YES; }

@dynamic horizontal;
@dynamic vertical;

- (instancetype)initWithHorizontal:(MADHorizontalAlignment)horizontal
						  vertical:(MADVerticalAlignment)vertical {
	if (self = [super init]) {
		_alignment = MADAlignmentMake(horizontal, vertical);
	}
	return self;
}

- (instancetype)initWithCoder:(NSCoder *)aDecoder {
	if (self = [super init]) {
		_alignment = MADAlignmentMake(MADHorizontalAlignmentUnknown, MADVerticalAlignmentUnknown);
		if ([aDecoder containsValueForKey:@"version"] &&
			[aDecoder containsValueForKey:@"horizontal"] &&
			[aDecoder containsValueForKey:@"vertical"]) {
			_alignment.horizontal = MADHorizontalAlignmentFromCoded([aDecoder decodeIntegerForKey:@"horizontal"]);
			_alignment.vertical = MADVerticalAlignmentFromCoded([aDecoder decodeIntegerForKey:@"vertical"]);
		} else {
			// Archives written before the versioned keys carry only the raw struct.
			NSUInteger length = 0;
			const uint8_t *bytes = [aDecoder decodeBytesForKey:@"a" returnedLength:&length];
			if (bytes != NULL && length >= sizeof(MADAlignment_t)) {
				MADAlignment_t decoded;
				memcpy(&decoded, bytes, sizeof(decoded));
				_alignment.horizontal = MADHorizontalAlignmentFromCoded(decoded.horizontal);
				_alignment.vertical = MADVerticalAlignmentFromCoded(decoded.vertical);
			}
		}
	}
	return self;
}

- (void)encodeWithCoder:(NSCoder *)aCoder {
	[aCoder encodeInteger:MADAlignmentCodingVersion forKey:@"version"];
	[aCoder encodeInteger:_alignment.horizontal forKey:@"horizontal"];
	[aCoder encodeInteger:_alignment.vertical forKey:@"vertical"];
	// Older readers know only the raw struct under "a"; keep writing it.
	[aCoder encodeBytes:(const uint8_t *)&_alignment length:sizeof(MADAlignment_t) forKey:@"a"];
}

- (MADHorizontalAlignment)horizontal {
	return _alignment.horizontal;
}

- (MADVerticalAlignment)vertical {
	return _alignment.vertical;
}

- (void)setHorizontal:(MADHorizontalAlignment)horizontal {
	_alignment.horizontal = horizontal;
}

- (void)setVertical:(MADVerticalAlignment)vertical {
	_alignment.vertical = vertical;
}

@end
