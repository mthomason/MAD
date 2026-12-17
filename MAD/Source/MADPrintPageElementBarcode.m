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
#import "RptqDocumentElement.h"
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/madlog.h>

#import <MADBarcodes/MADBarcode.h>

#import <Foundation/NSBundle.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>

NSString * const MADBarcodePayloadErrorDomain = @"com.everydayapps.mad.barcodepayload";

#pragma mark - Canonical encoder-input policy

typedef NS_ENUM(NSInteger, MADBarcodeCanonicalValueStatus) {
	MADBarcodeCanonicalValueStatusValue = 0,
	MADBarcodeCanonicalValueStatusNull,
	MADBarcodeCanonicalValueStatusAbsent,
	MADBarcodeCanonicalValueStatusUnsupportedType,
	MADBarcodeCanonicalValueStatusInvalidNumber,
	MADBarcodeCanonicalValueStatusLossyConversion,
	MADBarcodeCanonicalValueStatusMissingScale,
};

static NSError *MADBarcodePayloadError(MADBarcodePayloadErrorCode code, NSString *description, NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description ?: @"The barcode payload is invalid.";
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain: MADBarcodePayloadErrorDomain code: code userInfo: info];
}

/// Parses an exact decimal spelling (digits, optional sign, optional ASCII '.' and
/// an optional base-ten exponent) into its normalized digits and decimal power.
/// Nothing is rounded or converted through binary floating point.
static BOOL MADBarcodeCanonicalParseDecimalText(NSString *text, BOOL *outNegative,
												NSString **outDigits, NSInteger *outPower,
												NSString **outReason) {
	if (![text isKindOfClass:[NSString class]] || text.length == 0) {
		if (outReason) *outReason = @"the decimal has no digits";
		return NO;
	}
	NSUInteger index = 0;
	BOOL negative = NO;
	unichar first = [text characterAtIndex:0];
	if (first == '+' || first == '-') {
		negative = (first == '-');
		index++;
	}
	NSString *mantissa = [text substringFromIndex:index];
	NSInteger exponent = 0;
	NSRange expRange = [mantissa rangeOfString:@"E" options:NSBackwardsSearch];
	if (expRange.location == NSNotFound) expRange = [mantissa rangeOfString:@"e" options:NSBackwardsSearch];
	if (expRange.location != NSNotFound) {
		NSString *expText = [mantissa substringFromIndex:expRange.location + 1];
		mantissa = [mantissa substringToIndex:expRange.location];
		if (expText.length == 0) {
			if (outReason) *outReason = @"the decimal exponent is empty";
			return NO;
		}
		BOOL expNegative = NO;
		NSUInteger expIndex = 0;
		if ([expText characterAtIndex:0] == '+' || [expText characterAtIndex:0] == '-') {
			expNegative = ([expText characterAtIndex:0] == '-');
			expIndex++;
		}
		if (expIndex == expText.length) {
			if (outReason) *outReason = @"the decimal exponent has no digits";
			return NO;
		}
		for (; expIndex < expText.length; expIndex++) {
			unichar ch = [expText characterAtIndex:expIndex];
			if (ch < '0' || ch > '9') {
				if (outReason) *outReason = @"the decimal exponent is not numeric";
				return NO;
			}
			exponent = exponent * 10 + (NSInteger)(ch - '0');
			if (exponent > 1000) {
				if (outReason) *outReason = @"the decimal exponent is out of range";
				return NO;
			}
		}
		if (expNegative) exponent = -exponent;
	}
	NSRange dotRange = [mantissa rangeOfString:@"."];
	if (dotRange.location != NSNotFound) {
		if ([mantissa rangeOfString:@"." options:0
							   range:NSMakeRange(dotRange.location + 1,
												 mantissa.length - dotRange.location - 1)].location != NSNotFound) {
			if (outReason) *outReason = @"the decimal has more than one decimal point";
			return NO;
		}
	}
	NSMutableString *digits = [NSMutableString string];
	NSUInteger fractionLength = 0;
	BOOL sawDot = NO;
	for (NSUInteger i = 0; i < mantissa.length; i++) {
		unichar ch = [mantissa characterAtIndex:i];
		if (ch == '.') {
			sawDot = YES;
			continue;
		}
		if (ch < '0' || ch > '9') {
			if (outReason) *outReason = @"the decimal contains a non-digit";
			return NO;
		}
		[digits appendFormat:@"%C", ch];
		if (sawDot) fractionLength++;
	}
	if (digits.length == 0) {
		if (outReason) *outReason = @"the decimal has no digits";
		return NO;
	}
	NSUInteger leading = 0;
	while (leading + 1 < digits.length && [digits characterAtIndex:leading] == '0') leading++;
	if (leading > 0) [digits deleteCharactersInRange:NSMakeRange(0, leading)];
	BOOL zero = YES;
	for (NSUInteger i = 0; i < digits.length; i++) {
		if ([digits characterAtIndex:i] != '0') { zero = NO; break; }
	}
	if (zero) negative = NO;
	if (outNegative) *outNegative = negative;
	if (outDigits) *outDigits = [digits copy];
	if (outPower) *outPower = exponent - (NSInteger)fractionLength;
	return YES;
}

/// Renders exact digits at the declared scale: pads zeros, drops only trailing
/// zeros beyond the scale, and refuses to discard any non-zero digit.
static NSString *MADBarcodeCanonicalFormatScaled(NSString *digits, BOOL negative,
												  NSInteger power, NSInteger scale,
												  NSString **outReason) {
	NSInteger target = power + scale;
	NSMutableString *scaled = [digits mutableCopy];
	if (target >= 0) {
		if (target > 200) {
			if (outReason) *outReason = @"the decimal scale is out of range";
			return nil;
		}
		for (NSInteger i = 0; i < target; i++) [scaled appendString:@"0"];
	} else {
		NSInteger drop = -target;
		if ((NSUInteger)drop > scaled.length) {
			BOOL zero = YES;
			for (NSUInteger i = 0; i < scaled.length; i++) {
				if ([scaled characterAtIndex:i] != '0') { zero = NO; break; }
			}
			if (!zero) {
				if (outReason) *outReason = @"non-zero digits would be discarded at the declared scale";
				return nil;
			}
			scaled = [@"0" mutableCopy];
		} else {
			NSRange suffix = NSMakeRange(scaled.length - (NSUInteger)drop, (NSUInteger)drop);
			for (NSUInteger i = suffix.location; i < scaled.length; i++) {
				if ([scaled characterAtIndex:i] != '0') {
					if (outReason) *outReason = @"non-zero digits would be discarded at the declared scale";
					return nil;
				}
			}
			[scaled deleteCharactersInRange:suffix];
			if (scaled.length == 0) scaled = [@"0" mutableCopy];
		}
	}
	BOOL zero = YES;
	for (NSUInteger i = 0; i < scaled.length; i++) {
		if ([scaled characterAtIndex:i] != '0') { zero = NO; break; }
	}
	if (zero) negative = NO;
	NSUInteger minimumLength = (NSUInteger)scale + 1;
	while (scaled.length < minimumLength) [scaled insertString:@"0" atIndex:0];
	if (scale == 0) {
		return negative ? [@"-" stringByAppendingString:scaled] : [scaled copy];
	}
	NSUInteger split = scaled.length - (NSUInteger)scale;
	NSMutableString *result = [NSMutableString stringWithCapacity:scaled.length + 2];
	if (negative) [result appendString:@"-"];
	[result appendString:[scaled substringToIndex:split]];
	[result appendString:@"."];
	[result appendString:[scaled substringFromIndex:split]];
	return [result copy];
}

static BOOL MADBarcodeIsIntegerDataType(MADDataType dataType) {
	switch (dataType) {
		case MADDataTypeInteger:
		case MADDataTypeInt24:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeYear:
			return YES;
		default:
			return NO;
	}
}

/// One encoder input under the canonical machine-payload policy.  Strings stay
/// verbatim; exact integers use plain base ten; exact decimals use the declared
/// scale and an ASCII point with no grouping, currency, exponent or rounding;
/// binary floating point, booleans, dates, blobs and unknown types are refused.
static MADBarcodeCanonicalValueStatus MADBarcodeCanonicalFormatValue(id value,
																	 MADDataType dataType,
																	 NSInteger declaredScale,
																	 NSString * __autoreleasing *outPayload,
																	 NSString * __autoreleasing *outReason) {
	if (outPayload) *outPayload = nil;
	if (outReason) *outReason = nil;
	if (value == nil) {
		if (outPayload) *outPayload = @"";
		return MADBarcodeCanonicalValueStatusAbsent;
	}
	if (value == [NSNull null]) {
		if (outPayload) *outPayload = @"";
		return MADBarcodeCanonicalValueStatusNull;
	}
	if (dataType == MADDataTypeString || dataType == MADDataTypeVarChar) {
		if (![value isKindOfClass:[NSString class]]) {
			if (outReason) *outReason = @"a string input received a non-string value";
			return MADBarcodeCanonicalValueStatusUnsupportedType;
		}
		if (outPayload) *outPayload = [value copy];
		return MADBarcodeCanonicalValueStatusValue;
	}
	NSString *digits = nil;
	BOOL negative = NO;
	NSInteger power = 0;
	NSString *reason = nil;
	if (dataType == MADDataTypeDecimal || dataType == MADDataTypeNumber) {
		if (declaredScale < 0 || declaredScale > 38) {
			if (outReason) *outReason = @"the decimal field has no usable declared scale";
			return MADBarcodeCanonicalValueStatusMissingScale;
		}
		NSString *text = nil;
		if ([value isKindOfClass:[NSDecimalNumber class]]) {
			NSDecimalNumber *decimal = (NSDecimalNumber *)value;
			if ([decimal isEqualToNumber:[NSDecimalNumber notANumber]]) {
				if (outReason) *outReason = @"the decimal is not a finite number";
				return MADBarcodeCanonicalValueStatusInvalidNumber;
			}
			text = [decimal stringValue];
		} else if ([value isKindOfClass:[NSString class]]) {
			text = value;
		} else if (dataType == MADDataTypeNumber && [value isKindOfClass:[NSNumber class]] &&
				   !MADNumberIsBoolean((NSNumber *)value)) {
			const char *objCType = [(NSNumber *)value objCType];
			if (objCType != NULL &&
				(strcmp(objCType, @encode(double)) == 0 || strcmp(objCType, @encode(float)) == 0)) {
				if (outReason) *outReason = @"binary floating point has no exact canonical decimal payload";
				return MADBarcodeCanonicalValueStatusUnsupportedType;
			}
			text = [(NSNumber *)value stringValue];
		} else {
			if (outReason) *outReason = @"an exact decimal field received a non-decimal value";
			return MADBarcodeCanonicalValueStatusUnsupportedType;
		}
		if (!MADBarcodeCanonicalParseDecimalText(text, &negative, &digits, &power, &reason)) {
			if (outReason) *outReason = reason ?: @"the decimal text is invalid";
			return MADBarcodeCanonicalValueStatusInvalidNumber;
		}
	} else if (MADBarcodeIsIntegerDataType(dataType)) {
		if (![value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSDecimalNumber class]] ||
			MADNumberIsBoolean((NSNumber *)value)) {
			if (outReason) *outReason = @"an integer field received a non-integer value";
			return MADBarcodeCanonicalValueStatusUnsupportedType;
		}
		const char *objCType = [(NSNumber *)value objCType];
		if (objCType != NULL &&
			(strcmp(objCType, @encode(double)) == 0 || strcmp(objCType, @encode(float)) == 0)) {
			if (outReason) *outReason = @"binary floating point is not an exact integer";
			return MADBarcodeCanonicalValueStatusUnsupportedType;
		}
		if (!MADBarcodeCanonicalParseDecimalText([(NSNumber *)value stringValue], &negative, &digits, &power, &reason)) {
			if (outReason) *outReason = reason ?: @"the integer text is invalid";
			return MADBarcodeCanonicalValueStatusInvalidNumber;
		}
		declaredScale = 0;
	} else {
		if (outReason) {
			*outReason = [NSString stringWithFormat:
				@"the field type %@ has no canonical encoder-input rule",
				NSStringFromMADDataType(dataType)];
		}
		return MADBarcodeCanonicalValueStatusUnsupportedType;
	}
	NSString *formatted = MADBarcodeCanonicalFormatScaled(digits, negative, power, declaredScale, &reason);
	if (formatted == nil) {
		if (outReason) *outReason = reason ?: @"the value cannot be represented exactly";
		return MADBarcodeCanonicalValueStatusLossyConversion;
	}
	if (outPayload) *outPayload = formatted;
	return MADBarcodeCanonicalValueStatusValue;
}

static MADBarcodePayloadErrorCode MADBarcodePayloadCodeForStatus(MADBarcodeCanonicalValueStatus status) {
	switch (status) {
		case MADBarcodeCanonicalValueStatusMissingScale: return MADBarcodePayloadErrorMissingScale;
		case MADBarcodeCanonicalValueStatusInvalidNumber: return MADBarcodePayloadErrorInvalidNumber;
		case MADBarcodeCanonicalValueStatusLossyConversion: return MADBarcodePayloadErrorLossyConversion;
		default: return MADBarcodePayloadErrorUnsupportedType;
	}
}

static NSString *MADBarcodePayloadDescriptionForCode(MADBarcodePayloadErrorCode code) {
	switch (code) {
		case MADBarcodePayloadErrorMissingField:
			return NSLocalizedString(@"The barcode element's configured field is unavailable.", @"Error when a canonical barcode's configured field cannot be resolved.");
		case MADBarcodePayloadErrorReadFailed:
			return NSLocalizedString(@"The barcode element's field value could not be read.", @"Error when a canonical barcode cannot read its configured field.");
		case MADBarcodePayloadErrorMissingScale:
			return NSLocalizedString(@"The barcode element's decimal field has no usable declared scale.", @"Error when a canonical barcode's decimal field has no usable scale.");
		case MADBarcodePayloadErrorUnsupportedType:
			return NSLocalizedString(@"The barcode element's field type cannot be encoded canonically.", @"Error when a canonical barcode's field type is unsupported.");
		case MADBarcodePayloadErrorInvalidNumber:
			return NSLocalizedString(@"The barcode element's numeric value is not a finite exact decimal.", @"Error when a canonical barcode receives an invalid number.");
		case MADBarcodePayloadErrorLossyConversion:
			return NSLocalizedString(@"The barcode element's value cannot be represented exactly at its declared scale.", @"Error when a canonical barcode would have to round or discard digits.");
		case MADBarcodePayloadErrorEmptyPayload:
			return NSLocalizedString(@"The barcode element has no usable encoder payload.", @"Error when a canonical barcode's configured inputs produce an empty payload.");
		case MADBarcodePayloadErrorEncodingFailed:
			return NSLocalizedString(@"The barcode could not encode its payload.", @"Error when the encoder refuses a canonical barcode payload.");
	}
	return NSLocalizedString(@"The barcode payload is invalid.", @"Generic canonical barcode payload error.");
}

static NSError *MADBarcodeCanonicalRenderError(NSError *underlying, MADDocumentObjectDataReference *definition,
											   NSString *fieldKey) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = underlying.localizedDescription;
	NSString *reason = underlying.localizedFailureReason;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	info[NSUnderlyingErrorKey] = underlying;
	if (definition.item != nil) info[MADReportRenderElementIdentifierErrorKey] = @(definition.item.identifier);
	info[MADReportRenderPageIndexErrorKey] = @(definition.pageIndex);
	if (fieldKey.length > 0) info[MADReportRenderFieldKeyErrorKey] = fieldKey;
	info[MADReportRenderOperationErrorKey] = @"barcode";
	return [NSError errorWithDomain: MADReportRenderErrorDomain
							   code: MADReportRenderErrorPageBuildFailed
						   userInfo: info];
}

@implementation MADPrintPageElementBarcode {
	MADBarcode *_drawingObject;
}

- (void)initCanonicalWithDefinition:(MADDocumentObjectDataReferenceBarcode *)definition {
	BOOL configured1 = [definition inputIsConfigured:1];
	BOOL configured2 = [definition inputIsConfigured:2];
	BOOL static1 = [definition inputUsesStaticValue:1];
	BOOL static2 = [definition inputUsesStaticValue:2];
	BOOL field1 = configured1 && !static1;
	BOOL field2 = configured2 && !static2;
	NSString *fieldKey1 = field1 ? definition.fieldKey1 : nil;
	NSString *fieldKey2 = field2 ? definition.fieldKey2 : nil;

	if (field1 && fieldKey1.length == 0) {
		NSError *underlying = MADBarcodePayloadError(MADBarcodePayloadErrorMissingField,
			MADBarcodePayloadDescriptionForCode(MADBarcodePayloadErrorMissingField),
			NSLocalizedString(@"The configured field binding did not resolve to a result column key.", @"Failure reason when a barcode field binding has no column key."));
		[self setRenderError: MADBarcodeCanonicalRenderError(underlying, definition, nil)];
		self.text = @"";
		return;
	}
	if (field2 && fieldKey2.length == 0) {
		NSError *underlying = MADBarcodePayloadError(MADBarcodePayloadErrorMissingField,
			MADBarcodePayloadDescriptionForCode(MADBarcodePayloadErrorMissingField),
			NSLocalizedString(@"The configured second field binding did not resolve to a result column key.", @"Failure reason when a barcode's second field binding has no column key."));
		[self setRenderError: MADBarcodeCanonicalRenderError(underlying, definition, nil)];
		self.text = @"";
		return;
	}

	NSDictionary *rowData = nil;
	if (field1 || field2) {
		NSError *readError = nil;
		if (definition.datasource == nil) {
			readError = MADBarcodePayloadError(MADBarcodePayloadErrorReadFailed,
				MADBarcodePayloadDescriptionForCode(MADBarcodePayloadErrorReadFailed),
				NSLocalizedString(@"The element has no data source to read the field from.", @"Failure reason when a canonical barcode has no data source."));
			[self setRenderError: MADBarcodeCanonicalRenderError(readError, definition, field1 ? fieldKey1 : fieldKey2)];
			self.text = @"";
			return;
		}
		rowData = [definition.datasource dataForRow: definition.detailRowId error: &readError];
		if (readError != nil) {
			NSString *errorFieldKey = field1 ? fieldKey1 : fieldKey2;
			[self setRenderError: MADPrintPageElementDataError(readError, definition, errorFieldKey)];
			self.text = @"";
			return;
		}
	}

	NSString *input1 = @"";
	NSString *input2 = @"";
	BOOL suppressed = NO;
	for (NSInteger index = 1; index <= 2; index++) {
		BOOL configured = index == 1 ? configured1 : configured2;
		if (!configured) continue; // an unconfigured optional slot contributes nothing
		BOOL usesStatic = index == 1 ? static1 : static2;
		NSString *fieldKey = index == 1 ? fieldKey1 : fieldKey2;
		NSString *payload = nil;
		NSString *reason = nil;
		MADBarcodeCanonicalValueStatus status;
		if (usesStatic) {
			NSString *literal = index == 1 ? definition.staticInput1 : definition.staticInput2;
			status = MADBarcodeCanonicalFormatValue(literal, MADDataTypeString, 0, &payload, &reason);
		} else {
			NSDictionary *row = rowData;
			id rawValue = nil;
			MADValueResolutionStatus resolution = MADResolveRowValue(row, fieldKey, &rawValue);
			if (resolution == MADValueResolutionStatusNull) {
				suppressed = YES;
				break;
			}
			if (resolution != MADValueResolutionStatusValue) {
				MADBarcodePayloadErrorCode code = MADBarcodePayloadErrorMissingField;
				NSError *underlying = MADBarcodePayloadError(code,
					MADBarcodePayloadDescriptionForCode(code),
					[NSString stringWithFormat: @"The configured field '%@' is not present in the row read.", fieldKey ?: @""]);
				[self setRenderError: MADBarcodeCanonicalRenderError(underlying, definition, fieldKey)];
				self.text = @"";
				return;
			}
			MADDataType dataType = [definition inputDataType:index];
			NSInteger declaredScale = [definition inputDeclaredScale:index];
			status = MADBarcodeCanonicalFormatValue(rawValue, dataType, declaredScale, &payload, &reason);
		}
		if (status != MADBarcodeCanonicalValueStatusValue) {
			MADBarcodePayloadErrorCode code = MADBarcodePayloadCodeForStatus(status);
			NSError *underlying = MADBarcodePayloadError(code,
				MADBarcodePayloadDescriptionForCode(code),
				reason.length > 0 ? reason : @"the value cannot be encoded canonically");
			[self setRenderError: MADBarcodeCanonicalRenderError(underlying, definition, fieldKey)];
			self.text = @"";
			return;
		}
		if (index == 1) input1 = payload ?: @"";
		else input2 = payload ?: @"";
	}
	if (suppressed) {
		// A configured SQL NULL suppresses the entire symbol: no partial identifier
		// is drawn and no render error is reported.
		self.text = @"";
		_drawingObject = nil;
		return;
	}
	if (input1.length == 0 && input2.length == 0) {
		NSError *underlying = MADBarcodePayloadError(MADBarcodePayloadErrorEmptyPayload,
			MADBarcodePayloadDescriptionForCode(MADBarcodePayloadErrorEmptyPayload),
			NSLocalizedString(@"The configured inputs produced an empty encoder payload.", @"Failure reason when canonical barcode inputs are all empty."));
		[self setRenderError: MADBarcodeCanonicalRenderError(underlying, definition,
			field1 ? fieldKey1 : (field2 ? fieldKey2 : nil))];
		self.text = @"";
		return;
	}
	MADBarcode *barcode = [MADBarcode newBarcode: definition.barcode
										  input1: input1
										  input2: input2];
	NSString *encodeError = nil;
	NSData *renderData = [barcode renderedPNGDataWithErrorMessage: &encodeError];
	if (renderData == nil) {
		NSString *reason = encodeError.length > 0
			? encodeError
			: NSLocalizedString(@"The encoder refused the payload.", @"Failure reason when zint returns no image for a canonical barcode.");
		NSError *underlying = MADBarcodePayloadError(MADBarcodePayloadErrorEncodingFailed,
			MADBarcodePayloadDescriptionForCode(MADBarcodePayloadErrorEncodingFailed), reason);
		[self setRenderError: MADBarcodeCanonicalRenderError(underlying, definition,
			field1 ? fieldKey1 : (field2 ? fieldKey2 : nil))];
		self.text = @"";
		_drawingObject = nil;
		return;
	}
	_drawingObject = barcode;
	NSMutableString *text = [[NSMutableString alloc] initWithString: input1];
	if (input2.length > 0) [text appendString: input2];
	self.text = text;
}

- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceBarcode *)definition {
	if (self = [super init]) {
		if (definition.payloadMode == MADBarcodePayloadModeCanonical) {
			[self initCanonicalWithDefinition: definition];
			return self;
		}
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
