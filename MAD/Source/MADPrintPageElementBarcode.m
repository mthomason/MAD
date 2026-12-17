//
//  MADPrintPageElementBarcode.m
//  MAD
//
//  Created by Michael Thomason on 6/6/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADPrintPageElementBarcode.h"
#import "MADDocumentObjectDataReference.h"
#import "MADDocumentObjectDataReferenceBarcode.h"
#import "MADPrintPageRendererDataSource.h"
#import "MADValueProvider.h"
#import <MADFoundation/madlog.h>

#import <MADBarcodes/MADBarcode.h>

#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>

@implementation MADPrintPageElementBarcode {
	MADBarcode *_drawingObject;
}

- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceBarcode *)definition {
	if (self = [super init]) {
		BOOL usesStatic1 = definition.usesStaticInput1;
		BOOL usesStatic2 = definition.usesStaticInput2;
		NSString *fieldKey1 = usesStatic1 ? nil : definition.fieldKey1;
		NSString *fieldKey2 = usesStatic2 ? nil : definition.fieldKey2;

		// A row read is needed only for a field-backed input; a static input (or an
		// unbound one) answers from the element, with no row key to look up.  Two
		// field-backed inputs share the one per-row dictionary.
		NSDictionary *rowData = nil;
		if (!usesStatic1 || !usesStatic2) {
			NSError *readError = nil;
			rowData = [definition.datasource dataForRow:definition.detailRowId error:&readError];
			if (readError != nil) {
				NSString *errorFieldKey = nil;
				if (!usesStatic1 && fieldKey1.length > 0) {
					errorFieldKey = fieldKey1;
				} else if (!usesStatic2 && fieldKey2.length > 0) {
					errorFieldKey = fieldKey2;
				}
				[self setRenderError: MADPrintPageElementDataError(readError, definition, errorFieldKey)];
				self.text = @"";
				return self;
			}
		}

		NSString *input1 = nil;
		if (usesStatic1) {
			input1 = definition.staticInput1;
		} else {
			id rawValue = nil;
			MADValueResolutionStatus status = MADResolveRowValue(rowData, fieldKey1, &rawValue);
			id formattedValue = (status == MADValueResolutionStatusValue ||
								 status == MADValueResolutionStatusNull) ? rawValue : nil;
			input1 = [definition formattedStringForValue1: formattedValue] ?: @"";
		}
		NSString *input2 = nil;
		if (usesStatic2) {
			input2 = definition.staticInput2;
		} else {
			id rawValue = nil;
			MADValueResolutionStatus status = MADResolveRowValue(rowData, fieldKey2, &rawValue);
			id formattedValue = (status == MADValueResolutionStatusValue ||
								 status == MADValueResolutionStatusNull) ? rawValue : nil;
			input2 = [definition formattedStringForValue2: formattedValue] ?: @"";
		}

		MADBarcode *barcode = [MADBarcode newBarcode:definition.barcode
											input1:input1
											input2:input2];
		_drawingObject = barcode;

		// The line representations read -text; the barcode's content is the input the
		// drawing object encodes, first input then the optional second one.
		NSMutableString *text = [[NSMutableString alloc] initWithString:input1 ?: @""];
		if (input2.length > 0) [text appendString:input2];
		self.text = text;
	}
	return self;
}

- (void)drawInRect:(CGRect)rect {
	[_drawingObject drawInRect:rect];
}

- (NSData *)renderedImageData {
	return [_drawingObject renderedPNGData];
}

@end
