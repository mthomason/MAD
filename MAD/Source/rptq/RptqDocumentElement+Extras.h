//
//  RptqDocumentElement+Extras.h
//  Reports
//
//  Created by Michael Thomason on 2/22/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_RptqDocumentElement_Extras_h
#define Reports_RptqDocumentElement_Extras_h

#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqStoreContext.h>

#import <CoreGraphics/CGGeometry.h>

#import <MADDataStructures/MTProtocolLog.h>

#import <MADFoundation/MADDataType.h>

#import <MAD/RptqDocumentElementFactory.h>
#import <MAD/MADDocumentObjectType.h>

extern NSString * const MTDocumentObjectDefinationType;
extern NSString * const MTDocumentObjectDefinationObject;

extern NSString * const MTDocumentObjectDefinationAggregateType;
extern NSString * const MTDocumentObjectDefinationAggregatePivotNumber;
extern NSString * const MTDocumentObjectDefinationAggregatePivotType;
extern NSString * const MTDocumentObjectDefinationAggregateObjectId;
extern NSString * const MTDocumentObjectDefinationAggregateFunctionInputType;
extern NSString * const MTDocumentObjectDefinationField1;
extern NSString * const MTDocumentObjectDefinationField2;

@class MADSectionLayoutManager, UIFontDescriptor, RptqDocumentSection;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADDocumentElementDefinitionErrorDomain;

typedef NS_ENUM(NSInteger, MADDocumentElementDefinitionErrorCode) {
	MADDocumentElementDefinitionErrorUnsupportedCopy = 1,
	MADDocumentElementDefinitionErrorAmbiguousAggregateInput = 2,
	MADDocumentElementDefinitionErrorFormulaOwnedByAnotherAggregate = 3,
	MADDocumentElementDefinitionErrorAggregateReferenceNotFound = 4,
};

@interface RptqDocumentElement (Extras)
	<MTProtocolLog, RptqDocumentElementFactory>

	@property (readonly) MADPrintPageElementType documentObjectType;
	@property (readonly) CGRect frame;

	+ (nullable instancetype)newDocumentElementWithIdentifier:(int64_t)identifier
								   fromObjectContext:(RptqStoreContext *)context;

	+ (void)removeDocumentObject:(RptqDocumentElement *)documentObject
			   fromParentSection:(RptqDocumentSection *)section
			   withLayoutManager:(MADSectionLayoutManager *)layoutManager;

	+ (NSString *)keyCalculatedHeight;

	- (CGSize)sizeCalculated;
	- (CGSize)sizeContentView;
	- (CGRect)boundsCalculated;
	- (CGRect)paddingViewFrame;
	- (CGRect)boundsContentView;
	- (CGRect)elementViewFrame;
	- (CGRect)elementViewFrameDesigner;
	- (CGRect)elementViewFrameDesignerFrameCalculated;
	- (CGRect)borderRect;
	- (CGRect)paddingRect;
	- (CGRect)innerRect;

	- (void)setOriginPoint:(CGPoint)origin;
	- (void)setSizeValue:(CGSize)size;
	- (void)setSizeWidth:(float)w height:(float)h;

	- (double)spacingLeft;
	- (double)spacingTop;
	- (double)spacingBottom;
	- (double)spacingRight;

	- (NSString *)designerRepresentationText;

	- (CGFloat)borderLineTopAX;
	- (CGFloat)borderLineTopAY;
	- (CGFloat)borderLineTopBX;
	- (CGFloat)borderLineTopBY;
	- (CGFloat)borderLineBottomAX;
	- (CGFloat)borderLineBottomAY;
	- (CGFloat)borderLineBottomBX;
	- (CGFloat)borderLineBottomBY;
	- (CGFloat)borderLineLeftAX;
	- (CGFloat)borderLineLeftAY;
	- (CGFloat)borderLineLeftBX;
	- (CGFloat)borderLineLeftBY;
	- (CGFloat)borderLineRightAX;
	- (CGFloat)borderLineRightAY;
	- (CGFloat)borderLineRightBX;
	- (CGFloat)borderLineRightBY;

	- (void)setSizeWidth:(float)width;
	- (void)setSizeHeight:(float)height;

	- (NSString *)formattedString:(MADDataType)dataType forValue:(nullable id)value;

	/// As above, but `decimals` is the source field's scale (its schema `decimals`).
	/// The element's numeric format wins when it names a positive fraction count; a
	/// zero count is the unconfigured default, so it falls back to `decimals` rather
	/// than rounding every decimal to an integer.  Pass a negative value when there is
	/// no source scale (a barcode's text, say) to keep the numeric format's count.
	- (NSString *)formattedString:(MADDataType)dataType forValue:(nullable id)value decimals:(NSInteger)decimals;

	/// YES when `-newDefinitionCopyWithError:` can reproduce this element's
	/// definition losslessly. Does not insert, mutate or save anything.
	- (BOOL)canCreateDefinitionCopyWithError:(NSError * _Nullable __autoreleasing *)error;

	/// Inserts a fresh element of the same concrete kind into this element's
	/// store context and copies its content definition and relationships into
	/// it without adopting defaults intended for a new element. Placement,
	/// geometry and style are copied by the caller. A formula-linked aggregate
	/// gets a fresh formula entity; a formula is never shared with another
	/// aggregate. Returns nil and fills `error` without inserting anything when
	/// the source definition cannot be represented losslessly.
	- (nullable RptqDocumentElement *)newDefinitionCopyWithError:(NSError * _Nullable __autoreleasing *)error;

@end

NS_ASSUME_NONNULL_END

#endif
