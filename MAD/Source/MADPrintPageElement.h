//
//  MADPrintPageElement.h
//  MAD
//
//  Created by Michael Thomason on 6/5/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MADDocumentObject_h
#define MAD_MADDocumentObject_h

#import <Foundation/NSObject.h>
#import <Foundation/NSError.h>
#import <CoreGraphics/CGGeometry.h>

@class MADDocumentObjectDataReference, MADDocumentObjectDataReferenceLabelStatic, MADDocumentObjectDataReferenceLabelDynamic, MADDocumentObjectDataReferenceAggregate, MADDocumentObjectDataReferenceImage, MADDocumentObjectDataReferenceGroupKey, NSData;

@interface MADPrintPageElement : NSObject
@property (readonly, nonatomic, nullable) NSError *renderError;
- (instancetype)initWithDefinition:(__kindof MADDocumentObjectDataReference *)definition;
- (void)drawInRect:(CGRect)rect;
@end

@interface MADPrintPageElementText : MADPrintPageElement
@property (readwrite, nonatomic, copy) NSString *text;
- (instancetype)initWithDefinition:(__kindof MADDocumentObjectDataReference *)definition;
@end

@interface MADPrintPageElementTextStatic : MADPrintPageElementText
- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceLabelStatic *)definition;
@end

@interface MADPrintPageElementTextDynamic : MADPrintPageElementText
- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceLabelDynamic *)definition;
@end

@interface MADPrintPageElementImage : MADPrintPageElement
- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceImage *)definition;
/// The element's validated original PNG bytes, exposed on every platform so a
/// line representation can carry them to the formats that consume bytes (HTML,
/// the json-report image token).  Nil for an absent/empty placeholder.
- (nullable NSData *)renderedImageData;
@end

@interface MADPrintPageElementAggregate : MADPrintPageElementText
- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceAggregate *)definition;
@end

@interface MADPrintPageElementTextGroupKey : MADPrintPageElementText
- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceGroupKey *)definition;
@end

#endif
