//
//  MADDocumentObjectDataReferenceBarcode.h
//  MAD
//
//  Created by Michael on 5/18/25.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MADDocumentObjectDataReferenceBarcode_h
#define MAD_MADDocumentObjectDataReferenceBarcode_h

#import "MADDocumentObjectDataReference.h"

NS_ASSUME_NONNULL_BEGIN

@interface MADDocumentObjectDataReferenceBarcode : MADDocumentObjectDataReference

@property (nonatomic, copy, readonly) NSString *fieldKey1;
@property (nonatomic, copy, readonly) NSString *fieldKey2;
@property (nonatomic, strong, readonly) id <MADBarcodeProtocol> barcode;

// An input is either a static string the element carries or a field's value:
// a barcode with no field reference answers YES here and hands back the static
// input, so the drawing object never looks up a nil row key.
@property (nonatomic, assign, readonly) BOOL usesStaticInput1;
@property (nonatomic, assign, readonly) BOOL usesStaticInput2;
@property (nonatomic, copy, readonly) NSString *staticInput1;
@property (nonatomic, copy, readonly) NSString *staticInput2;
- (NSString *)formattedStringForValue1:(id)value;
- (NSString *)formattedStringForValue2:(id)value;

/// The persisted encoder-input policy; unset/0 is the legacy adapter and 1 is
/// the canonical machine-payload policy.
@property (nonatomic, readonly) MADBarcodePayloadMode payloadMode;

/// Canonical input metadata (1-based slot).  A slot is configured when it has
/// an explicit static flag or a field binding; an unconfigured optional slot
/// contributes nothing.  A static flag wins over a field binding, matching the
/// legacy path's precedence.  The declared scale is the schema field's decimals
/// or -1 when no schema field exists.
- (BOOL)inputIsConfigured:(NSInteger)inputIndex;
- (BOOL)inputUsesStaticValue:(NSInteger)inputIndex;
- (MADDataType)inputDataType:(NSInteger)inputIndex;
- (NSInteger)inputDeclaredScale:(NSInteger)inputIndex;

@end

NS_ASSUME_NONNULL_END

#endif
