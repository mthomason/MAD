//
//  MADReportLineRepresentation.m
//  MAD Designer
//
//  Created by Michael Thomason on 10/25/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADReportLineRepresentation.h"
#import "MADDocumentObjectTypeDescriptor.h"
#import "MADImageResource.h"

// The text-carrying drawing object's one property, declared here rather than imported:
// MADPrintPageElementText is an Apple-only class (MADSources.cmake), and this file
// compiles on both platforms.
@protocol MADReportLineTextElement <NSObject>
@property (nonatomic, readonly, copy) NSString *text;
@end

// The image-carrying drawing objects (MADPrintPageElementBarcode and
// MADPrintPageElementImage), declared rather than imported for the same reason.
@protocol MADReportLineImageElement <NSObject>
- (NSData *)renderedImageData;
@end

@interface MADReportLineRepresentation ()

	@property (nonatomic, strong) NSObject *object;

@end

@implementation MADReportLineRepresentation {
	MADPrintPageElementType _type;
	NSData *_imageData;
	BOOL _imageDataResolved;
}

@synthesize elementOffset = _elementOffset, characterOffset = _characterOffset;
@synthesize frame = _frame;

- (void)dealloc {
	_object = nil;
}

- (instancetype)init {
	return [self initWithObject:@"" type:MADPrintPageElementTypeLabelStatic frame:CGRectZero];
}

- (instancetype)initWithObject:(id)object type:(MADPrintPageElementType)type frame:(CGRect)frame {
	if (self = [super init]) {
		self.object = object;
		_frame = frame;
		_type = type;
	}
	return self;
}

- (MADPrintPageElementType)elementType {
	return _type;
}

- (NSString *)label {
	if ([self.object isKindOfClass:[NSString class]]) {
		return (NSString *)self.object;
	} else {
		return [MADDocumentObjectTypeDescriptor localizedStringForType:_type];
	}
}

- (NSString *)text {
	id object = self.object;
	if ([object respondsToSelector: @selector(text)]) {
		return [(id <MADReportLineTextElement>)object text];
	}
	return nil;
}

- (NSData *)imageData {
	if (!_imageDataResolved) {
		_imageDataResolved = YES;
		id object = self.object;
		if ([object respondsToSelector: @selector(renderedImageData)]) {
			_imageData = [(id <MADReportLineImageElement>)object renderedImageData];
		}
	}
	return _imageData;
}

- (nullable MADStaticImageResource *)staticImageResource {
	id object = self.object;
	if ([object respondsToSelector: @selector(staticImageResource)]) {
		return [(MADPrintPageElementImage *)object staticImageResource];
	}
	return nil;
}

- (nullable NSNumber *)staticImageElementIdentifier {
	id object = self.object;
	if ([object respondsToSelector: @selector(imageElementIdentifier)]) {
		return [(MADPrintPageElementImage *)object imageElementIdentifier];
	}
	return nil;
}

#pragma mark - MADTextRepresentationProtocol

- (NSUInteger)characterCount { return self.label.length; }

- (NSUInteger)elementCount { return 1; }

@end
