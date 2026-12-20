//
//  RptqDocumentElement+Extras.m
//  Reports
//
//  Created by Michael Thomason on 2/22/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "RptqStoreContext.h"
#import "RptqDocumentElement+Extras.h"

#import "MADAlignment.h"
#import "MADFont.h"

#import "RptqDirectionalAsymmetry.h"
#import "RptqNumericFormat.h"
#import "RptqAlignment.h"
#import "RptqRect+Extras.h"
#import "RptqSize+Extras.h"
#import "RptqPoint+Extras.h"
#import "RptqTextStyle.h"
#import "RptqBorder+Extras.h"
#import "RptqQueryField+Extras.h"
#import "RptqDocumentElementGroupKey.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqDocumentElementAggregate+Extras.h"
#import "RptqDocumentElementFormula.h"
#import "RptqDocumentElementGroupKey.h"
#import "RptqDocumentElementLabel.h"
#import "RptqDocumentElementImage.h"
#import "RptqDocumentElementImage+Extras.h"
#import "RptqDocumentElementLabelDataField.h"
#import "RptqDocumentElementBarcode.h"
#import "RptqDocumentSection+Extras.h"
#import "RptqDocumentSectionRows.h"
#import "RptqDirectionalAsymmetry+Extras.h"
#import "RptqDirectionalProperty+Extras.h"

#import "MADSectionLayoutManager.h"

#import "MADCurrencyFormatter.h"

#import <MADFoundation/MADStringUtilities.h>
#import <MADFoundation/MADDataType.h>

#include <TargetConditionals.h>
#if defined(__APPLE__) && TARGET_OS_IPHONE
#import <UIKit/UIFontDescriptor.h>
#import <UIKit/UIGeometry.h>
#elif defined(__APPLE__) && TARGET_OS_OSX
#import <AppKit/NSFontDescriptor.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>
#else
#import <UIKit/UIGeometry.h>
#endif

#import <Foundation/NSDictionary.h>
#import <Foundation/NSNumberFormatter.h>
#import <Foundation/NSSortDescriptor.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSDateFormatter.h>
#import <Foundation/NSLocale.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSData.h>

#import <math.h>
#import <MADFoundation/madlog.h>

static os_log_t rptq_log;

NSString * const MTDocumentObjectDefinationType = @"MTDocumentObjectDefinationType";
NSString * const MTDocumentObjectDefinationObject = @"MTDocumentObjectDefinationObject";

NSString * const MTDocumentObjectDefinationAggregateType = @"MTDocumentObjectDefinationAggregateType";
NSString * const MTDocumentObjectDefinationAggregatePivotNumber = @"MTDocumentObjectDefinationAggregatePivotNumber";
NSString * const MTDocumentObjectDefinationAggregatePivotType = @"MTDocumentObjectDefinationAggregatePivotType";
NSString * const MTDocumentObjectDefinationAggregateObjectId = @"MTDocumentObjectDefinationAggregateObjectId";
NSString * const MTDocumentObjectDefinationAggregateFunctionInputType = @"MTDocumentObjectDefinationAggregateFunctionInputType";

NSString * const MTDocumentObjectDefinationField1 = @"MTDocumentObjectDefinationField1";
NSString * const MTDocumentObjectDefinationField2 = @"MTDocumentObjectDefinationField2";

NSString * const MADDocumentElementDefinitionErrorDomain = @"com.everydayapps.mad.documentelement";

static NSError *MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorCode code, NSString *message) {
	return [NSError errorWithDomain: MADDocumentElementDefinitionErrorDomain
							   code: code
						   userInfo: @{ NSLocalizedDescriptionKey: message }];
}

// The report's own locale comes first: the numeric format stores the locale the
// report was designed in ("en_US" in the store's text column), and the rendered text
// is part of the report rather than of the machine that renders it (docs/project/registers/BUGS.md, the
// rendered-currency entry).
//
// When the document does not say -- the legacy samples, and anything converted before
// the element factory started recording it -- the fallback is a fixed locale, not
// [NSLocale currentLocale].  The machine's locale is exactly what made the same
// document render "$0.99" on Apple and "$ 0.99" in the Linux image: the image's
// current locale is en_US_POSIX, whose currency has a space after the symbol and no
// grouping.  Everywhere else -- a document that carries a locale -- the two platforms
// agree byte for byte, measured for en_US, fr_FR, de_DE, ja_JP, en_GB and es_ES
// (Linux/README.md).  en_US is the fallback because it is the locale the samples were
// designed in: the reference PDF's bytes do not move.
// GNUstep's -[NSLocale localeIdentifier] may carry ICU keyword settings after
// an '@' (for example en_US@calendar=gregorian;currency=usd;...).  New
// elements record the portable language_region prefix instead, so the stored
// identifier stays valid for layout interchange and serve clients on every
// platform.
static NSString *MADDefaultNumericFormatLocaleIdentifier(void) {
	NSString *identifier = [NSLocale currentLocale].localeIdentifier;
	if (![identifier isKindOfClass: [NSString class]] || identifier.length == 0) return @"en_US";
	NSRange keywords = [identifier rangeOfString: @"@"];
	if (keywords.location != NSNotFound && keywords.location > 0) {
		identifier = [identifier substringToIndex: keywords.location];
	}
	return identifier.length > 0 ? identifier : @"en_US";
}

static NSLocale *MADNumericFormatLocale(RptqNumericFormat *format) {
	id locale = format.locale;
	if ([locale isKindOfClass: [NSLocale class]]) return locale;
	if ([locale isKindOfClass: [NSString class]] && [locale length] > 0) {
		return [NSLocale localeWithLocaleIdentifier: locale];
	}
	return [NSLocale localeWithLocaleIdentifier: @"en_US"];
}

// GNUstep's locale data spells the yen sign fullwidth (U+FFE5, ￥) where Apple's uses
// U+00A5 (¥) -- the one character that differed in a 60-case, six-locale comparison of
// the two platforms' currency output.  The symbol is taken from the locale and written
// explicitly, normalized, so both platforms write the same one.
static NSString *MADPortableCurrencySymbol(NSString *symbol) {
	if (symbol.length == 0) return symbol;
	NSMutableString *portable = [symbol mutableCopy];
	[portable replaceOccurrencesOfString: @"\uFFE5" withString: @"\u00A5"
								 options: 0 range: NSMakeRange(0, portable.length)];
	return portable;
}

// One formatter per locale and precision: the currency style is locale's, and two
// elements in one document may not share one.  The fraction digits are the document's
// own -- the numeric format's decimalCount -- because the locale's default is not the
// same everywhere: GNUstep's currency style renders no fraction digits for any locale
// (measured: en_US gives "$1" where Apple gives "$0.99"), so leaving it to the locale
// makes the same report render differently on the two platforms (docs/project/registers/BUGS.md).
static NSNumberFormatter *MADCurrencyNumberFormatter(NSLocale *locale, NSInteger decimalCount) {
	static NSMutableDictionary <NSString *, NSNumberFormatter *> *formatters;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		formatters = [[NSMutableDictionary alloc] init];
	});
	NSString *key = [[NSString alloc] initWithFormat: @"%@|%ld", locale.localeIdentifier ?: @"", (long)decimalCount];
	NSNumberFormatter *formatter = formatters[key];
	if (formatter == nil) {
		formatter = [[NSNumberFormatter alloc] init];
		formatter.locale = locale;
		formatter.numberStyle = NSNumberFormatterCurrencyStyle;
		// A negative count is a corrupt store value, not a precision; the cast would
		// wrap it into a huge NSUInteger.
		if (decimalCount >= 0) {
			formatter.minimumFractionDigits = (NSUInteger)decimalCount;
			formatter.maximumFractionDigits = (NSUInteger)decimalCount;
		}
		NSString *symbol = MADPortableCurrencySymbol([locale objectForKey: NSLocaleCurrencySymbol]);
		if (symbol != nil) formatter.currencySymbol = symbol;
		formatters[key] = formatter;
	}
	return formatter;
}

// NSNumberFormatter formats through binary floating point on GNUstep and rounds
// an 18-digit exact decimal (12345678901234.5678 became .5700).  Learn the
// locale's currency layout from the same formatter with a small integral sample,
// then place the exact scaled decimal digits into that layout unchanged.
static NSDictionary <NSString *, id> *MADCurrencyExactTemplate(NSNumberFormatter *formatter, NSString *key, NSInteger decimalCount) {
	static NSMutableDictionary <NSString *, NSDictionary <NSString *, id> *> *templates;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		templates = [[NSMutableDictionary alloc] init];
	});
	NSDictionary <NSString *, id> *cached = templates[key];
	if (cached != nil) return cached;
	NSString *positive = [formatter stringFromNumber: [NSDecimalNumber decimalNumberWithString: @"1234567"]];
	NSString *negative = [formatter stringFromNumber: [NSDecimalNumber decimalNumberWithString: @"-1234567"]];
	if (positive == nil || negative == nil) return nil;
	NSCharacterSet *notDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
	NSRange posFirst = [positive rangeOfCharacterFromSet: notDigits.invertedSet];
	NSRange negFirst = [negative rangeOfCharacterFromSet: notDigits.invertedSet];
	if (posFirst.location == NSNotFound || negFirst.location == NSNotFound) return nil;
	// prefix: characters before the first digit; suffix: characters after the
	// last digit (scan past a currency suffix/code to find the final digit).
	NSUInteger posEnd = positive.length;
	while (posEnd > posFirst.location) {
		unichar c = [positive characterAtIndex: posEnd - 1];
		if (c >= '0' && c <= '9') break;
		posEnd--;
	}
	if (posEnd <= posFirst.location) return nil;
	NSUInteger negEnd = negative.length;
	while (negEnd > negFirst.location) {
		unichar c = [negative characterAtIndex: negEnd - 1];
		if (c >= '0' && c <= '9') break;
		negEnd--;
	}
	if (negEnd <= negFirst.location) return nil;
	NSString *posPrefix = [positive substringToIndex: posFirst.location];
	NSString *posSuffix = [positive substringFromIndex: posEnd];
	NSString *negPrefix = [negative substringToIndex: negFirst.location];
	NSString *negSuffix = [negative substringFromIndex: negEnd];
	// Walk the integer sample's digits to learn grouping separator and decimal
	// separator; the sample has exactly seven integer digits.
	NSMutableArray <NSString *> *between = [NSMutableArray array];
	NSMutableString *digits = [NSMutableString string];
	NSString *pending = @"";
	NSUInteger digitCount = 0;
	for (NSUInteger i = posFirst.location; i < posEnd; i++) {
		unichar c = [positive characterAtIndex: i];
		if (c >= '0' && c <= '9') {
			[digits appendFormat: @"%C", c];
			[between addObject: pending];
			pending = @"";
			digitCount++;
		} else {
			pending = [pending stringByAppendingFormat: @"%C", c];
		}
	}
	if (digitCount < 7) return nil;
	NSString *groupSeparator = @"";
	for (NSUInteger i = 1; i < 7; i++) {
		if (i < between.count && [(NSString *)between[i] length] > 0) {
			groupSeparator = between[i];
			break;
		}
	}
	NSString *decimalSeparator = @"";
	if (decimalCount > 0 && between.count > 7) decimalSeparator = between[7];
	NSInteger groupSize = 3;
	if (groupSeparator.length == 0) {
		groupSize = 0;
	} else {
		// Count the last integer group in the sample ("1,234,567" -> 3).
		NSUInteger last = 6, count = 1;
		while (last > 0) {
			last--;
			if ([(NSString *)between[last + 1] length] == 0) count++;
			else break;
		}
		if (count > 0) groupSize = (NSInteger)count;
	}
	NSDictionary <NSString *, id> *template = @{
		@"posPrefix": posPrefix, @"posSuffix": posSuffix,
		@"negPrefix": negPrefix, @"negSuffix": negSuffix,
		@"groupSeparator": groupSeparator, @"decimalSeparator": decimalSeparator,
		@"groupSize": @(groupSize),
	};
	templates[key] = template;
	return template;
}

static NSString *MADCurrencyExactFormatCanonical(NSString *canonical, NSLocale *locale, NSInteger decimalCount);

static NSString *MADCurrencyExactDecimalString(NSDecimalNumber *value, NSLocale *locale, NSInteger decimalCount) {
	if (locale == nil) return nil;
	NSString *spelled = value.stringValue;
	if (spelled == nil || MADDecimalStringIsNonFinite(spelled)) return nil;
	NSString *canonical = MADDecimalCanonicalString(spelled);
	if (canonical == nil) return nil;
	return MADCurrencyExactFormatCanonical(canonical, locale, decimalCount);
}

static NSString *MADCurrencyExactFormatCanonical(NSString *canonical, NSLocale *locale, NSInteger decimalCount) {
	if (decimalCount < 0) decimalCount = 0;
	if (decimalCount > 38) decimalCount = 38;
	NSNumberFormatter *formatter = MADCurrencyNumberFormatter(locale, decimalCount);
	NSString *key = [[NSString alloc] initWithFormat: @"%@|%ld", locale.localeIdentifier ?: @"", (long)decimalCount];
	NSDictionary <NSString *, id> *template = MADCurrencyExactTemplate(formatter, key, decimalCount);
	if (template == nil) return nil;
	NSString *scaled = decimalCount > 0 ? MADDecimalStringAtScale(canonical, decimalCount) : MADDecimalCanonicalString(canonical);
	if (scaled == nil) return nil;
	BOOL negative = [scaled hasPrefix: @"-"];
	NSString *unsignedText = negative ? [scaled substringFromIndex: 1] : scaled;
	NSRange dot = [unsignedText rangeOfString: @"."];
	NSString *integerPart = dot.location == NSNotFound ? unsignedText : [unsignedText substringToIndex: dot.location];
	NSString *fractionPart = dot.location == NSNotFound ? @"" : [unsignedText substringFromIndex: dot.location + 1];
	if (decimalCount > 0 && fractionPart.length < (NSUInteger)decimalCount) {
		NSMutableString *padded = [fractionPart mutableCopy];
		while (padded.length < (NSUInteger)decimalCount) [padded appendString: @"0"];
		fractionPart = padded;
	}
	NSInteger groupSize = [template[@"groupSize"] integerValue];
	NSString *groupSeparator = template[@"groupSeparator"];
	NSMutableString *grouped = [NSMutableString stringWithCapacity: integerPart.length + 8];
	if (groupSize > 0 && integerPart.length > (NSUInteger)groupSize) {
		NSUInteger lead = integerPart.length % (NSUInteger)groupSize;
		if (lead > 0) [grouped appendString: [integerPart substringToIndex: lead]];
		NSUInteger position = lead;
		while (position < integerPart.length) {
			if (grouped.length > 0) [grouped appendString: groupSeparator];
			[grouped appendString: [integerPart substringWithRange: NSMakeRange(position, (NSUInteger)groupSize)]];
			position += (NSUInteger)groupSize;
		}
	} else {
		[grouped appendString: integerPart];
	}
	NSMutableString *result = [NSMutableString string];
	[result appendString: negative ? template[@"negPrefix"] : template[@"posPrefix"]];
	[result appendString: grouped];
	if (decimalCount > 0) {
		[result appendString: template[@"decimalSeparator"]];
		[result appendString: fractionPart];
	}
	[result appendString: negative ? template[@"negSuffix"] : template[@"posSuffix"]];
	return [result copy];
}

//
//             Box model refresher
//
//  ..............................................
//  :                Margin                      :
//  :    ------------Border------------------    :
//  :    |           Padding                |    :
//  :    |                                  |    :
//  :    |  |----------------------------|  |    :
//  :    |  |     Inner Content          |  |    :
//  :    |  |----------------------------|  |    :
//  :    |                                  |    :
//  :    |           Padding                |    :
//  :    ------------Border------------------    :
//  :                Margin                      :
//  :.............................................
//
//

static inline CGFloat MADDocObjSizeWidthCalculated(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat);
static inline CGFloat MADDocObjSizeHeightCalculated(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat);
static inline CGRect MADDocObjFrameCalculated(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat);
static inline double paddingViewBoundsSizeHeight(double, double, double);
static inline double paddingViewBoundsSizeWidth(double, double, double);

static inline double paddingViewBoundsSizeHeight(double paddingTop, double paddingBottom, double sizeHeight) {
	return paddingTop + paddingBottom + sizeHeight;
}

static inline double paddingViewBoundsSizeWidth(double paddingLeft, double paddingRight, double sizeWidth) {
	return paddingLeft + paddingRight + sizeWidth;
}

static inline CGFloat MADDocObjSizeWidthCalculated(CGFloat paddingLeft, CGFloat borderWidthLeft, CGFloat marginLeft, CGFloat sizewidth, CGFloat marginRight, CGFloat borderWidthRight, CGFloat paddingRight) {
	return paddingLeft + borderWidthLeft + marginLeft + sizewidth + marginRight + borderWidthRight +
							paddingRight;
}

static inline CGFloat MADDocObjSizeHeightCalculated(CGFloat paddingTop, CGFloat borderHeightTop, CGFloat marginTop, CGFloat sizeheight, CGFloat marginBottom, CGFloat borderHeightBottom, CGFloat paddingBottom) {
	return paddingTop + borderHeightTop + marginTop + sizeheight + marginBottom + borderHeightBottom + paddingBottom;
}

static inline CGRect MADDocObjFrameCalculated(CGFloat x, CGFloat sx, CGFloat y, CGFloat sy, CGFloat w, CGFloat sw, CGFloat h, CGFloat wh) {
	return CGRectMake(x + sx, y + sy, w + sw, h + wh);
}

@implementation RptqDocumentElement (Extras)

#pragma mark -
#pragma mark Overrides

// Core Data created the value satellites here and handed out identifier/dropIndex
// pairs; the store context mints the identifier, so this re-creates the satellites
// and keeps dropIndex auto-incrementing off the highest existing element.
- (void)awakeFromInsert {
	RptqStoreContext *context = self.storeContext;
	if (self.alignment == nil) {
		self.alignment = (RptqAlignment *)[context insertObjectForEntity:NSStringFromClass([RptqAlignment class]) identifier:0];
	}
	if (self.border == nil) {
		self.border = (RptqBorder *)[context insertObjectForEntity:NSStringFromClass([RptqBorder class]) identifier:0];
	}
	if (self.dropPoint == nil) {
		self.dropPoint = (RptqPoint *)[context insertObjectForEntity:NSStringFromClass([RptqPoint class]) identifier:0];
	}
	if (self.margin == nil) {
		self.margin = (RptqDirectionalAsymmetry *)[context insertObjectForEntity:NSStringFromClass([RptqDirectionalAsymmetry class]) identifier:0];
	}
	if (self.numericFormat == nil) {
		RptqNumericFormat *numericFormat = (RptqNumericFormat *)[context insertObjectForEntity:NSStringFromClass([RptqNumericFormat class]) identifier:0];
		// The locale the element was designed in, as the identifier the store keeps in
		// its text column.  Without it the rendered money falls back to a fixed locale
		// (MADNumericFormatLocale), which is right for old documents and wrong for a
		// French user's new ones.
		numericFormat.locale = (id)MADDefaultNumericFormatLocaleIdentifier();
		self.numericFormat = numericFormat;
	}
	if (self.padding == nil) {
		self.padding = (RptqDirectionalAsymmetry *)[context insertObjectForEntity:NSStringFromClass([RptqDirectionalAsymmetry class]) identifier:0];
	}
	if (self.rect == nil) {
		self.rect = (RptqRect *)[context insertObjectForEntity:NSStringFromClass([RptqRect class]) identifier:0];
	}
	if (self.textStyle == nil) {
		self.textStyle = (RptqTextStyle *)[context insertObjectForEntity:NSStringFromClass([RptqTextStyle class]) identifier:0];
	}

	self.fontname = [MADFont defaultFamily];
	self.fontsize = [MADFont defaultSize];

	int64_t lastDropIndex = 0;
	for (RptqDocumentElement *element in [context objectsForEntity:NSStringFromClass([RptqDocumentElement class])]) {
		if (element.dropIndex > lastDropIndex) lastDropIndex = element.dropIndex;
	}
	self.dropIndex = lastDropIndex + 1;
}

#pragma mark -
#pragma mark Static Helpers

+ (void)load {
	if (self == [RptqDocumentElement class]) {
		NSString *c = NSStringFromClass([RptqDocumentElement class]);
		rptq_log = os_log_create("com.mad", c.UTF8String);
	}
}

+ (instancetype)newDocumentElementWithIdentifier:(int64_t)identifier
							   fromObjectContext:(RptqStoreContext *)context {
	return (RptqDocumentElement *)[context objectForEntity:NSStringFromClass([RptqDocumentElement class])
												identifier:identifier];
}

+ (void)removeDocumentObject:(RptqDocumentElement *)documentObject
		   fromParentSection:(RptqDocumentSection *)section
		   withLayoutManager:(MADSectionLayoutManager *)layoutManager {
	if (!documentObject || !section || !layoutManager) {
		os_log_error(rptq_log, "Invalid parameters in removeDocumentObject");
		return;
	}
	
	@try {
		RptqDocumentSectionRows *sectionRow = documentObject.inSectionRow;
		NSOrderedSet *sectionRowHasObjects =  documentObject.inSectionRow.hasObjects;
		NSUInteger deleteIndex = [sectionRowHasObjects indexOfObject:documentObject];
		if (deleteIndex == NSNotFound) {
			os_log_error(rptq_log, "Document object not found in section row");
			return;
		}
		
		NSMutableOrderedSet *hasObjects = documentObject.inSectionRow.hasObjects.mutableCopy;
		[hasObjects removeObjectAtIndex:deleteIndex];
		
		NSNumber *identifier = @(documentObject.identifier);
		[layoutManager removeItemWithID:identifier];
		[layoutManager layout];
		
		sectionRow.hasObjects = hasObjects;
		documentObject.inSectionRow = nil;
		section.height = (float)layoutManager.size.height;
	} @catch (NSException *exception) {
		os_log_error(rptq_log, "Exception in removeDocumentObject: %{public}@", exception.reason);
	}
}

#pragma mark -
#pragma mark Keys

+ (NSString *)keyCalculatedHeight { return @"calculatedHeight"; }

+ (NSString *)keyInSectionRow { return NSStringFromSelector(@selector(inSectionRow)); }

+ (NSString *)keyRowNumber {
	NSString *result = [self keyInSectionRow];
	result = [MADStringUtilities stringByAppendingPeriod: result];
	result = [result stringByAppendingString:NSStringFromSelector(@selector(rowNumber))];
	return result;
}

+ (NSString *)keyInSection {
	NSString *result = [MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(inSectionRow))];
	return [result stringByAppendingString: NSStringFromSelector(@selector(inSection))];
}

+ (NSString *)keySize {
	NSString *result = NSStringFromSelector(@selector(size));
	return result;
}

+ (NSString *)keyMargin {
	NSString *result = NSStringFromSelector(@selector(margin));
	return result;
}

+ (NSString *)keyPadding {
	NSString *result = NSStringFromSelector(@selector(padding));
	return result;
}

+ (NSString *)keyBorderWidthTop {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(border))];
		result = [result stringByAppendingString:NSStringFromSelector(@selector(width))];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:NSStringFromSelector(@selector(top))];
	}
	return key;
}

+ (NSString *)keyBorderWidthBottom {
	static NSString *key = nil;
	if (key == nil) {
		NSString *keyBottom = [RptqDirectionalAsymmetry keyBottom];
		NSString *result = [MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(border))];
		result = [result stringByAppendingString:NSStringFromSelector(@selector(width))];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyBottom];
	}
	return key;
}

+ (NSString *)keyBorderWidthLeft {
	static NSString *key = nil;
	if (key == nil) {
		NSString *keyLeft = [RptqDirectionalAsymmetry keyLeft];
		NSString *result = [MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(border))];
		result = [result stringByAppendingString:NSStringFromSelector(@selector(width))];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyLeft];
	}
	return key;
}

+ (NSString *)keyBorderWidthRight {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = NSStringFromSelector(@selector(border));
		NSString *keyRight = [RptqDirectionalAsymmetry keyRight];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		result = [result stringByAppendingString:NSStringFromSelector(@selector(width))];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyRight];
	}
	return key;
}

+ (NSString *)keyPaddingTop {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [self keyPadding];
		NSString *keyTop = [RptqDirectionalAsymmetry keyTop];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyTop];
	}
	return key;
}

+ (NSString *)keyPaddingBottom {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [self keyPadding];
		NSString *keyBottom = [RptqDirectionalAsymmetry keyBottom];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyBottom];
	}
	return key;
}

+ (NSString *)keyPaddingLeft {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [self keyPadding];
		NSString *keyLeft = [RptqDirectionalAsymmetry keyLeft];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyLeft];
	}
	return key;
}

+ (NSString *)keyPaddingRight {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [self keyPadding];
		NSString *keyRight = [RptqDirectionalAsymmetry keyRight];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyRight];
	}
	return key;
}

+ (NSString *)keyMarginTop {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [self keyMargin];
		NSString *keyTop = [RptqDirectionalAsymmetry keyTop];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyTop];
	}
	return key;
}

+ (NSString *)keyMarginBottom {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [self keyMargin];
		NSString *keyBottom = [RptqDirectionalAsymmetry keyBottom];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyBottom];
	}
	return key;
}

+ (NSString *)keyMarginLeft {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [self keyMargin];
		NSString *keyLeft = [RptqDirectionalAsymmetry keyLeft];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:keyLeft];
	}
	return key;
}

+ (NSString *)keyMarginRight {
	static NSString *key = nil;
	if (key == nil) {
		key = [[MADStringUtilities stringByAppendingPeriod: [self keyMargin]] stringByAppendingString:[RptqDirectionalAsymmetry keyRight]];
	}
	return key;
}

+ (NSString *)keyRectOriginY {
	static NSString *key = nil;
	if (key == nil) {
		key = [[MADStringUtilities stringByAppendingPeriod: [[MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(rect))] stringByAppendingString:NSStringFromSelector(@selector(origin))]] stringByAppendingString:NSStringFromSelector(@selector(y))];
	}
	return key;
}

+ (NSString *)keyRectOriginX {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(rect))];
		result = [result stringByAppendingString:NSStringFromSelector(@selector(origin))];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:NSStringFromSelector(@selector(x))];
	}
	return key;
}

+ (NSString *)keyRectSizeHeight {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(rect))];
		result = [result stringByAppendingString:NSStringFromSelector(@selector(size))];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString: NSStringFromSelector(@selector(height))];
	}
	return key;
}

+ (NSString *)keyRectSizeWidth {
	static NSString *key = nil;
	if (key == nil) {
		NSString *result = [MADStringUtilities stringByAppendingPeriod: NSStringFromSelector(@selector(rect))];
		result = [result stringByAppendingString:NSStringFromSelector(@selector(size))];
		result = [MADStringUtilities stringByAppendingPeriod: result];
		key = [result stringByAppendingString:NSStringFromSelector(@selector(width))];
	}
	return key;
}





/*
			 //Sample code for fetchRequestElementsInSection
			results = [managedObjectContext executeFetchRequest: fetchRequestElements
														  error: &error];
			
			NSString *keyBorderWidthBottom = [RptqDocumentElement keyBorderWidthBottom];
			NSString *keyBorderWidthTop = [RptqDocumentElement keyBorderWidthTop];
			NSString *keyPaddingTop = [RptqDocumentElement keyPaddingTop];
			NSString *keyPaddingBottom = [RptqDocumentElement keyPaddingBottom];
			NSString *keyMarginTop = [RptqDocumentElement keyMarginTop];
			NSString *keyMarginBottom = [RptqDocumentElement keyMarginBottom];
			NSString *keyRectOriginY = [RptqDocumentElement keyRectOriginY];
			NSString *keyRectSizeHeight = [RptqDocumentElement keyRectSizeHeight];
			
			NSNumber *borderWidthBottom, *borderWidthTop, *paddingTop, *paddingBottom,
			*marginTop, *marginBottom, *originY, *sizeHeight;
			for (NSDictionary *result in results) {
				borderWidthBottom = result[keyBorderWidthBottom];
				borderWidthTop = result[keyBorderWidthTop];
				paddingBottom = result[keyPaddingBottom];
				paddingTop = result[keyPaddingTop];
				marginBottom = result[keyMarginBottom];
				marginTop = result[keyMarginTop];
				originY = result[keyRectOriginY];
				sizeHeight = result[keyRectSizeHeight];
				
				height = MAX(height,
							 borderWidthBottom.floatValue + borderWidthTop.floatValue +
							 paddingBottom.floatValue + paddingTop.floatValue +
							 marginBottom.floatValue + marginTop.floatValue +
							 originY.floatValue + sizeHeight.floatValue);
			}

 */





+ (NSPredicate *)comparisonPredicateInSection:(int64_t)sectionID {
	NSString *keyInSection = [self keyInSection];
	NSExpression *left, *right;
	left = [NSExpression expressionForKeyPath:keyInSection];
	right = [NSExpression expressionForConstantValue:@(sectionID)];
	return [NSComparisonPredicate predicateWithLeftExpression: left
											  rightExpression: right
													 modifier: NSDirectPredicateModifier
														 type: NSEqualToPredicateOperatorType
													  options: 0];
}

#pragma mark -
#pragma mark Overrides

- (void)setSizeWidth:(float)width {
	self.rect.size.width = width;
}

- (void)setSizeHeight:(float)height {
	self.rect.size.height = height;
}

- (void)setHorizontalAlignment:(MADHorizontalAlignment)alignment {
	self.alignment.horizontal = alignment;
}

- (void)setVerticalAlignment:(MADVerticalAlignment)alignment {
	self.alignment.vertical = alignment;
}

- (CGPoint)placementPoint {
	CGPoint placementPoint = [(NSValue *)self.dropPoint CGPointValue];
	return placementPoint;
}

- (void)setSizeWidth:(float)w height:(float)h {
	self.rect.size.width = w;
	self.rect.size.height = h;
}

- (void)setSizeValue:(CGSize)size {
	self.rect.size.width = (float)size.width;
	self.rect.size.height = (float)size.height;
}

- (void)setOriginPoint:(CGPoint)or {
	self.rect.origin.x = (float)or.x;
	self.rect.origin.y = (float)or.y;
}

- (double)spacingLeft {
	return self.margin.left + self.border.width.left + self.padding.left;
}

- (double)spacingRight {
	return self.margin.right + self.border.width.right + self.padding.right;
}

- (double)spacingTop {
	return self.margin.top + self.border.width.top + self.padding.top;
}

- (double)spacingBottom {
	return self.margin.bottom + self.border.width.bottom + self.padding.bottom;
}

- (CGFloat)sizeWidthCalculated {
	return MADDocObjSizeWidthCalculated(self.padding.left,
										self.border.width.left,
										self.margin.left,
										self.rect.size.width,
										self.margin.right,
										self.border.width.right,
										self.padding.right);
}

- (CGFloat)sizeHeightCalculated {
	return MADDocObjSizeHeightCalculated(self.padding.top,
										 self.border.width.top,
										 self.margin.top,
										 self.rect.size.height,
										 self.margin.bottom,
										 self.border.width.bottom,
										 self.padding.bottom);
}

- (CGSize)innerSize {
	return CGSizeMake(self.rect.size.width, self.rect.size.height);
}

- (CGSize)sizeCalculated {
	CGFloat width = MADDocObjSizeWidthCalculated(self.padding.left,
												 self.border.width.left,
												 self.margin.left,
												 self.rect.size.width,
												 self.margin.right,
												 self.border.width.right,
												 self.padding.right);
	CGFloat height = MADDocObjSizeHeightCalculated(self.padding.top,
												   self.border.width.top,
												   self.margin.top,
												   self.rect.size.height,
												   self.margin.bottom,
												   self.border.width.bottom,
												   self.padding.bottom);
	return CGSizeMake(width, height);
}

- (CGRect)boundsCalculated {
	CGFloat width = MADDocObjSizeWidthCalculated(self.padding.left,
												 self.border.width.left,
												 self.margin.left,
												 self.rect.size.width,
												 self.margin.right,
												 self.border.width.right,
												 self.padding.right);
	CGFloat height = MADDocObjSizeHeightCalculated(self.padding.top,
												   self.border.width.top,
												   self.margin.top,
												   self.rect.size.height,
												   self.margin.bottom,
												   self.border.width.bottom,
												   self.padding.bottom);
	return CGRectMake(CGPointZero.x, CGPointZero.y, width, height);
}

- (CGSize)sizeContentView {
	return CGSizeMake(self.rect.size.width, self.rect.size.height);
}

- (CGRect)boundsContentView {
	return CGRectMake(CGPointZero.x, CGPointZero.y, self.rect.size.width, self.rect.size.height);
}

- (CGRect)paddingViewBounds {
	double w = paddingViewBoundsSizeWidth(self.padding.left,
										  self.padding.right,
										  self.rect.size.width);
	double h = paddingViewBoundsSizeHeight(self.padding.top,
										   self.padding.bottom,
										   self.rect.size.height);
	return CGRectMake(CGPointZero.x, CGPointZero.y, w, h);
}

- (CGRect)paddingViewFrame {
	CGRect paddingViewBounds = [self paddingViewBounds];
	return CGRectMake(CGPointZero.x + self.margin.left,
					  CGPointZero.y + self.margin.top,
					  paddingViewBounds.size.width, paddingViewBounds.size.height);
}

- (CGRect)elementViewBounds {
	return CGRectMake(CGPointZero.x, CGPointZero.y, self.rect.size.width, self.rect.size.height);
}

- (CGRect)elementViewFrameDesignerFrameCalculated {
	return CGRectMake(self.rect.origin.x, self.rect.origin.y, self.rect.size.width, self.rect.size.height);
}

- (CGRect)elementViewFrameDesigner {
	return CGRectMake(self.rect.origin.x, self.rect.origin.y, self.rect.size.width, self.rect.size.height);
}

- (CGRect)frame {
	return MADDocObjFrameCalculated(self.rect.origin.x, self.spacingLeft,
									self.rect.origin.y, self.spacingTop,
									self.rect.size.width, self.spacingRight,
									self.rect.size.height, self.spacingBottom);
}

- (CGRect)elementViewFrame {
	return CGRectMake(self.rect.origin.x,
					  self.rect.origin.y,
					  self.rect.size.width + self.margin.left + self.margin.right + self.border.width.left + self.border.width.right + self.padding.left + self.padding.right,
					  self.rect.size.height + self.margin.top + self.margin.bottom + self.border.width.top + self.border.width.bottom + self.padding.top + self.padding.bottom);
}

//For lines in box model, each x and y coordnate for the point pairs needed to make up the line.

- (CGFloat)borderLineTopAX {
	return CGPointZero.x + self.margin.left;
}

- (CGFloat)borderLineTopAY {
	return CGPointZero.y + self.margin.top;
}
- (CGFloat)borderLineTopBX {
	return CGPointZero.x + self.margin.left + self.border.width.left + self.padding.left +
		self.rect.size.width + self.padding.right + self.border.width.right;
}

- (CGFloat)borderLineTopBY {
	return CGPointZero.y + self.margin.top;
}

- (CGFloat)borderLineBottomAX {
	return CGPointZero.x + self.margin.left;
}

- (CGFloat)borderLineBottomAY {
	return CGPointZero.y + self.margin.top + self.border.width.top + self.padding.top +
		self.rect.size.height + self.padding.bottom + self.border.width.bottom;
}
- (CGFloat)borderLineBottomBX {
	return CGPointZero.x + self.margin.left + self.border.width.left + self.padding.left +
		self.rect.size.width + self.padding.right + self.border.width.right;
}

- (CGFloat)borderLineBottomBY {
	return CGPointZero.y + self.margin.top + self.border.width.top + self.padding.top +
		self.rect.size.height + self.padding.bottom + self.border.width.bottom;
}

- (CGFloat)borderLineLeftAX {
	return [self borderLineTopAX];
}

- (CGFloat)borderLineLeftAY {
	return [self borderLineTopAY];
}
- (CGFloat)borderLineLeftBX {
	return [self borderLineBottomAX];
}

- (CGFloat)borderLineLeftBY {
	return [self borderLineBottomAY];
}
- (CGFloat)borderLineRightAX {
	return [self borderLineTopBX];
}

- (CGFloat)borderLineRightAY {
	return [self borderLineTopBY];
}

- (CGFloat)borderLineRightBX {
	return [self borderLineBottomBX];
}

- (CGFloat)borderLineRightBY {
	return [self borderLineBottomBY];
}

- (CGRect)borderRect {
	return CGRectMake(CGPointZero.x + self.margin.left,
					  CGPointZero.y + self.margin.top,
					  self.rect.size.width + self.border.width.left + self.border.width.right + self.padding.left + self.padding.right,
					  self.rect.size.height + self.border.width.top + self.border.width.bottom + self.padding.top + self.padding.bottom);
}

- (CGRect)paddingRect {
	return CGRectMake(CGPointZero.x + self.margin.left + self.border.width.left,
					  CGPointZero.y + self.margin.top + self.border.width.top,
					  self.rect.size.width + self.padding.left + self.padding.right,
					  self.rect.size.height + self.padding.top + self.padding.bottom);
}

- (CGRect)innerRect {
	return CGRectMake(CGPointZero.x + self.margin.left + self.border.width.left + self.padding.left,
					  CGPointZero.y + self.margin.top + self.border.width.top + self.padding.top,
					  self.rect.size.width,
					  self.rect.size.height);
}

#pragma mark - Member

- (MADPrintPageElementType)documentObjectType {
	return self.type;
}

- (NSString *)designerRepresentationText {
	if (self.documentObjectType == MADPrintPageElementTypeWhtiespace) {
		return @"";
	}
	@throw NSInternalInconsistencyException;
}

- (NSString *)formattedString:(MADDataType)dataType forValue:(id)value {
	return [self formattedString:dataType forValue:value decimals:-1];
}

- (NSString *)formattedString:(MADDataType)dataType forValue:(id)value decimals:(NSInteger)decimals {
	// NSNull is how a NULL read from a source database arrives here -- it is not nil,
	// so it used to fall through to the branches below, whose text paths all end in
	// -initWithFormat:@"%@", which writes NSNull as "<null>".  That is what appeared
	// on the report.  The date branches were worse: NSNull is not NSData, NSString or
	// NSNumber, so the interval defaulted to 0 and a NULL date printed as the epoch.
	// A NULL has no representation, so it is empty at the source instead.
	if (!value || [value isKindOfClass:[NSNull class]]) {
		return @"";
	}

	NSString *result = nil;

	switch (dataType) {
	
		case MADDataTypeYear:
			if ([value isKindOfClass:[NSString class]]) {
				result = value;
			} else if ([value isKindOfClass:[NSNumber class]]) {
				result = [[NSString alloc] initWithFormat:@"%ld", (long)((NSNumber *)value).integerValue];
			} else {
				result = [[NSString alloc] initWithFormat:@"%@", value];
			}
			break;
			
		case MADDataTypeGeometry:
			result = [[NSString alloc] initWithFormat:@"%@", value];
			break;
			
		case MADDataTypeImage:
			result = [[NSString alloc] initWithFormat:@"%@", value];
			break;
			
		case MADDataTypeSet:
			result = [[NSString alloc] initWithFormat:@"%@", value];
			break;
			
		case MADDataTypeUnknown:
			result = [[NSString alloc] initWithFormat:@"%@", value];
			break;
			
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp: {
			static NSDateFormatter *dateformatter;
			static NSDateFormatter *timeformatter;
			static NSDateFormatter *dateTimeformatter;
			if (dateformatter == nil) {
				dateformatter = [[NSDateFormatter alloc] init];
				dateformatter.dateStyle = NSDateFormatterShortStyle;
				dateformatter.timeStyle = NSDateFormatterNoStyle;
			}
			if (timeformatter == nil) {
				timeformatter = [[NSDateFormatter alloc] init];
				timeformatter.dateStyle = NSDateFormatterNoStyle;
				timeformatter.timeStyle = NSDateFormatterShortStyle;
			}
			if (dateTimeformatter == nil) {
				dateTimeformatter = [[NSDateFormatter alloc] init];
				dateTimeformatter.dateStyle = NSDateFormatterShortStyle;
				dateTimeformatter.timeStyle = NSDateFormatterShortStyle;
			}
			NSDate *d = nil;
			if ([value isKindOfClass:[NSData class]]) {
				d = value;
			} else {
				NSTimeInterval t = 0;
				if ([value isKindOfClass:[NSString class]]) {
					t = (NSTimeInterval)((NSString *)value).longLongValue;
				} else if ([value isKindOfClass:[NSNumber class]]) {
					t = (NSTimeInterval)[value longLongValue];
				}
				d = [NSDate dateWithTimeIntervalSince1970:t];
			}
			switch (dataType) {
				case MADDataTypeDate:
					result = [dateformatter stringFromDate:d];
					break;
				case MADDataTypeDateTime:
					result = [dateTimeformatter stringFromDate:d];
					break;
				case MADDataTypeTime:
					result = [timeformatter stringFromDate:d];
					break;
					
				case MADDataTypeTimeStamp:
					result = [dateformatter stringFromDate:d];
					break;

				default:
					result = [[NSString alloc] initWithFormat:@"%@", value];
					break;
			}
  
			break;
		}
		
		case MADDataTypeBlob:
			result = [[NSString alloc] initWithFormat:@"%@", value];
			break;
			
		case MADDataTypeBit:
		case MADDataTypeFloat:
		case MADDataTypeInteger:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeEnum:
		case MADDataTypeDouble:
		case MADDataTypeDecimal:
		case MADDataTypeNumber:
		{
			if ([value isKindOfClass:[NSNumber class]]) {
				// Read the model's formatting object once per value: the stored
				// properties resolve through the portable store and repeated
				// `self.numericFormat` lookups dominated decimal presentation.
				RptqNumericFormat *numericFormat = self.numericFormat;
				BOOL currencyEnabled = ((MADCurrencyFormatter *)numericFormat).enabled;
				NSInteger configuredDigits = numericFormat.decimalCount;
				if (currencyEnabled) {
					NSLocale *numericLocale = MADNumericFormatLocale(numericFormat);
					if ([value isKindOfClass:[NSDecimalNumber class]]) {
						result = MADCurrencyExactDecimalString((NSDecimalNumber *)value, numericLocale, configuredDigits);
					}
					if (result == nil) {
						NSNumberFormatter *formatter = MADCurrencyNumberFormatter(numericLocale, configuredDigits);
						result = [formatter stringFromNumber:value];
					}
				} else {
					// The numeric format's count is the author's choice; zero is the
					// unconfigured default, so a decimal value keeps its source field's
					// scale instead of being rounded to an integer.
					NSInteger digits = configuredDigits;
					if (digits <= 0 && decimals > 0) digits = decimals;
					if (digits < 0) digits = 0;
					if (digits > 38) digits = 38;
					BOOL integralType = dataType == MADDataTypeBit || dataType == MADDataTypeInteger ||
						dataType == MADDataTypeLong || dataType == MADDataTypeLongLong ||
						dataType == MADDataTypeInt24 || dataType == MADDataTypeEnum;
					const char *objCType = [(NSNumber *)value objCType];
					BOOL floatingNumber = objCType != NULL && (objCType[0] == 'f' || objCType[0] == 'd');
					BOOL exactDecimalType = dataType == MADDataTypeDecimal;
					if (exactDecimalType && [value isKindOfClass:[NSDecimalNumber class]]) {
						NSDecimalNumber *decimal = (NSDecimalNumber *)value;
						NSString *text = decimal.stringValue;
						NSString *canonical = text != nil ? MADDecimalCanonicalString(text) : nil;
						if (canonical == nil && MADDecimalStringIsNonFinite(text)) canonical = text;
						result = canonical != nil ? MADDecimalStringAtScale(canonical, digits) : text;
					} else if (integralType && !floatingNumber) {
						// Keep the full 64-bit integer exactly: -floatValue rounds to
						// 24 significant bits and longLongValue misreads an unsigned
						// BIT(64) value as negative.  A configured fractional count
						// still pads with zeroes (101 at 2 places is 101.00).
						BOOL unsignedValue = objCType != NULL &&
							(objCType[0] == 'Q' || objCType[0] == 'L' ||
							 objCType[0] == 'I' || objCType[0] == 'S' || objCType[0] == 'C');
						NSString *integerText = unsignedValue
							? [NSString stringWithFormat:@"%llu", [(NSNumber *)value unsignedLongLongValue]]
							: [NSString stringWithFormat:@"%lld", [(NSNumber *)value longLongValue]];
						if (digits > 0) {
							NSMutableString *padded = [integerText mutableCopy];
							[padded appendString:@"."];
							for (NSInteger i = 0; i < digits; i++) [padded appendString:@"0"];
							result = padded;
						} else {
							result = integerText;
						}
					} else {
						NSMutableString *format;
						format = [[NSMutableString alloc] initWithString:@"%."];
						[format appendFormat:@"%ld", (long)digits];
						[format appendString:@"f"];
						result = [[NSString alloc] initWithFormat:format, [(NSNumber *)value doubleValue]];
					}
				}
			} else if ([value isKindOfClass:[NSString class]] &&
					   dataType == MADDataTypeDecimal) {
				NSString *text = (NSString *)value;
				RptqNumericFormat *numericFormat = self.numericFormat;
				BOOL currencyEnabled = ((MADCurrencyFormatter *)numericFormat).enabled;
				NSInteger configuredDigits = numericFormat.decimalCount;
				if (currencyEnabled) {
					NSString *canonical = MADDecimalStringIsNonFinite(text) ? nil : MADDecimalCanonicalString(text);
					NSLocale *numericLocale = MADNumericFormatLocale(numericFormat);
					if (canonical != nil) {
						result = MADCurrencyExactFormatCanonical(canonical, numericLocale, configuredDigits);
					}
					if (result == nil) {
						NSNumberFormatter *formatter = MADCurrencyNumberFormatter(numericLocale, configuredDigits);
						result = [formatter stringFromNumber:value];
					}
				} else {
					NSInteger digits = configuredDigits;
					if (digits <= 0 && decimals > 0) digits = decimals;
					if (digits < 0) digits = 0;
					if (digits > 38) digits = 38;
					result = MADDecimalStringAtScale(text, digits);
				}
			} else {
				result = [[NSString alloc] initWithFormat:@"%@", value];
			}
			break;
		}
		case MADDataTypeString:
			result = [[NSString alloc] initWithFormat:@"%@", value];
			break;
		default:
			result = [[NSString alloc] initWithFormat:@"%@", value];
			break;
	}
	if (result == nil) {
		result = @"";
	}
	return result;
}

#pragma mark -
#pragma mark MTProtocolLog

- (NSString *)toString {
	return [self toStringDebug];
}

- (NSString *)toStringDebug {
	return [[NSString alloc] initWithFormat: @"%@-%@", self, [self designerRepresentationText]];
}

- (NSString *)toStringHumanReadable {
	return [self designerRepresentationText];
}

- (NSAttributedString *)toAttributedString {
	return nil;
}

- (NSString *)debugDescriptionType {
	switch (self.type) {
		case MADPrintPageElementTypeAggregate:
			return @"Aggregate";
			break;
			
		case MADPrintPageElementTypeChart:
			return @"Chart";
			break;
			
		case MADPrintPageElementTypeFormula:
			return @"Formula";
			break;
			
		case MADPrintPageElementTypeGroupKey:
			return @"Group Key";
			break;

		case MADPrintPageElementTypeImage:
			return @"Image";
			break;
			
		case MADPrintPageElementTypeLabelDynamic:
			return @"Dynamic";
			break;
			
		case MADPrintPageElementTypeLabelStatic:
			return @"Static";
			break;
			
		case MADPrintPageElementTypeWhtiespace:
			return @"Whitespace";
			break;
			
		case MADPrintPageElementTypeBarcode:
			return @"Barcode";
			break;

		default:
			return @"Unknown";
			break;
	}
}

#if defined(__APPLE__) && TARGET_OS_IPHONE
// The renderer's path: only MADPrintPageRenderer (not in the Linux
// build) asks for one, and UIFontDescriptor is UIKit's.
- (UIFontDescriptor *)fontDescriptor {
	UIFontDescriptorSymbolicTraits traits = 0;
	if (self.textStyle.italic) traits     |= UIFontDescriptorTraitItalic;
	if (self.textStyle.bold)   traits     |= UIFontDescriptorTraitBold;
	
	NSDictionary *fontAttributes = @{
		UIFontDescriptorFamilyAttribute: self.fontname ?: [MADFont defaultFamily],
		UIFontDescriptorSizeAttribute: @(self.fontsize),
		UIFontDescriptorTraitsAttribute: @{UIFontSymbolicTrait: @(traits)}
	};
	
	return [[UIFontDescriptor alloc] initWithFontAttributes:fontAttributes];
}
#elif defined(__APPLE__) && TARGET_OS_OSX
- (NSFontDescriptor *)fontDescriptor {
	NSFontDescriptorSymbolicTraits traits = 0;
	if (self.textStyle.italic) traits     |= NSFontDescriptorTraitItalic;
	if (self.textStyle.bold)   traits     |= NSFontDescriptorTraitBold;

	NSDictionary *fontAttributes = @{
		NSFontFamilyAttribute: self.fontname ?: [MADFont defaultFamily],
		NSFontSizeAttribute: @(self.fontsize),
		NSFontTraitsAttribute: @{NSFontSymbolicTrait: @(traits)}
	};

	return [[NSFontDescriptor alloc] initWithFontAttributes:fontAttributes];
}
#endif

- (BOOL)canCreateDefinitionCopyWithError:(NSError * __autoreleasing *)error {
	if (self.storeContext == nil) {
		if (error) *error = MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorUnsupportedCopy,
			@"The element is not attached to a store context and cannot be copied.");
		return NO;
	}
	if ([self isKindOfClass:[RptqDocumentElementAggregate class]]) {
		RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)self;
		if (aggregate.aggregateField != nil && aggregate.aggregateFunction != nil) {
			if (error) *error = MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorAmbiguousAggregateInput,
				@"The aggregate links both a query field and a formula; copying would have to drop one of them.");
			return NO;
		}
		RptqDocumentElementFormula *formula = aggregate.aggregateFunction;
		if (formula != nil) {
			if (![formula isKindOfClass:[RptqDocumentElementFormula class]] || formula.storeContext == nil) {
				if (error) *error = MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorFormulaOwnedByAnotherAggregate,
					@"The aggregate's linked formula is not a stored formula definition and cannot be copied.");
				return NO;
			}
			RptqDocumentElementAggregate *owner = formula.includedInAggregateObject;
			if (owner != nil && owner != aggregate) {
				if (error) *error = MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorFormulaOwnedByAnotherAggregate,
					@"The aggregate's linked formula belongs to another aggregate; copying would steal it.");
				return NO;
			}
		}
		return YES;
	}
	if ([self isKindOfClass:[RptqDocumentElementLabelDataField class]] ||
		[self isKindOfClass:[RptqDocumentElementLabel class]] ||
		[self isKindOfClass:[RptqDocumentElementImage class]] ||
		[self isKindOfClass:[RptqDocumentElementBarcode class]] ||
		[self isKindOfClass:[RptqDocumentElementFormula class]]) {
		return YES;
	}
	if (error) *error = MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorUnsupportedCopy,
		[NSString stringWithFormat: @"Element %lld (%@) cannot be duplicated losslessly.", (long long)self.identifier, NSStringFromClass([self class])]);
	return NO;
}

- (nullable RptqDocumentElement *)newDefinitionCopyWithError:(NSError * __autoreleasing *)error {
	if (![self canCreateDefinitionCopyWithError:error]) return nil;
	RptqStoreContext *context = self.storeContext;
	RptqDocumentElement *copy = (RptqDocumentElement *)[context insertObjectForEntity: NSStringFromClass([self class]) identifier: 0];
	if (copy == nil) {
		if (error) *error = MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorUnsupportedCopy,
			@"The element definition could not be inserted for copying.");
		return nil;
	}
	copy.type = self.type;
	if (self.numericFormat != nil) {
		RptqNumericFormat *destinationFormat = copy.numericFormat;
		if (destinationFormat == nil) {
			destinationFormat = (RptqNumericFormat *)[context insertObjectForEntity:NSStringFromClass([RptqNumericFormat class]) identifier:0];
			copy.numericFormat = destinationFormat;
		}
		destinationFormat.enabled = self.numericFormat.enabled;
		destinationFormat.decimalCount = self.numericFormat.decimalCount;
		id locale = self.numericFormat.locale;
		destinationFormat.locale = locale != nil ? (id)[locale copy] : nil;
	}

	if ([self isKindOfClass:[RptqDocumentElementLabelDataField class]]) {
		RptqDocumentElementLabelDataField *source = (RptqDocumentElementLabelDataField *)self;
		RptqDocumentElementLabelDataField *destination = (RptqDocumentElementLabelDataField *)copy;
		destination.referencesQueryField = source.referencesQueryField;
		destination.fieldID = [source.fieldID copy];
		destination.tableID = [source.tableID copy];
		destination.text = [source.text copy];
	} else if ([self isKindOfClass:[RptqDocumentElementLabel class]]) {
		RptqDocumentElementLabel *source = (RptqDocumentElementLabel *)self;
		((RptqDocumentElementLabel *)copy).text = [source.text copy];
	} else if ([self isKindOfClass:[RptqDocumentElementAggregate class]]) {
		RptqDocumentElementAggregate *source = (RptqDocumentElementAggregate *)self;
		RptqDocumentElementAggregate *destination = (RptqDocumentElementAggregate *)copy;
		destination.functionType = source.functionType;
		destination.groupType = source.groupType;
		destination.groupNumber = source.groupNumber;
		if (source.aggregateFunction != nil) {
			NSError *formulaError = nil;
			RptqDocumentElement *formulaCopy = [source.aggregateFunction newDefinitionCopyWithError:&formulaError];
			if (formulaCopy == nil) {
				// No partial definition: the aggregate copy inserted above must not
				// survive a failed formula-copy step.
				[context deleteObject:copy error:NULL];
				if (error) *error = formulaError ?: MADDocumentElementDefinitionError(MADDocumentElementDefinitionErrorUnsupportedCopy,
					@"The aggregate's formula definition could not be copied.");
				return nil;
			}
			// Setting the aggregate side wires the formula's to-one inverse to this
			// copy; the source formula never moves away from its original aggregate.
			destination.aggregateField = nil;
			destination.aggregateFunction = (RptqDocumentElementFormula *)formulaCopy;
		} else {
			destination.aggregateFunction = nil;
			destination.aggregateField = source.aggregateField;
		}
	} else if ([self isKindOfClass:[RptqDocumentElementImage class]]) {
		RptqDocumentElementImage *source = (RptqDocumentElementImage *)self;
		RptqDocumentElementImage *destination = (RptqDocumentElementImage *)copy;
		[destination setPngData: [[source pngData] copy]];
		destination.presentation = source.presentation;
		destination.referencesField = source.referencesField;
	} else if ([self isKindOfClass:[RptqDocumentElementBarcode class]]) {
		RptqDocumentElementBarcode *source = (RptqDocumentElementBarcode *)self;
		RptqDocumentElementBarcode *destination = (RptqDocumentElementBarcode *)copy;
		destination.barcodeType = source.barcodeType;
		destination.humanReadable = source.humanReadable;
		destination.showErrorMessage = source.showErrorMessage;
		destination.barcodeBorderStyle = source.barcodeBorderStyle;
		destination.barcodeBorderType = source.barcodeBorderType;
		destination.barcodeBorderWidth = source.barcodeBorderWidth;
		destination.barcodeHeight = source.barcodeHeight;
		destination.whitespaceWidth = source.whitespaceWidth;
		destination.scale = source.scale;
		destination.add2dComponent = source.add2dComponent;
		destination.inputMode = source.inputMode;
		destination.payloadMode = source.payloadMode;
		destination.option1 = source.option1;
		destination.option2 = source.option2;
		destination.option3 = source.option3;
		destination.useStaticInput1 = source.useStaticInput1;
		destination.useStaticInput2 = source.useStaticInput2;
		destination.inputStatic1 = [source.inputStatic1 copy];
		destination.inputStatic2 = [source.inputStatic2 copy];
		destination.inputField1 = [source.inputField1 copy];
		destination.inputField2 = [source.inputField2 copy];
		destination.referencesField1 = source.referencesField1;
		destination.referencesField2 = source.referencesField2;
	} else if ([self isKindOfClass:[RptqDocumentElementFormula class]]) {
		RptqDocumentElementFormula *source = (RptqDocumentElementFormula *)self;
		RptqDocumentElementFormula *destination = (RptqDocumentElementFormula *)copy;
		destination.functionScope = source.functionScope;
		destination.functionType = source.functionType;
		destination.inputType = source.inputType;
		destination.name = [source.name copy];
		destination.resultType = source.resultType;
		destination.source = [source.source copy];
	}
	return copy;
}

- (id)debugQuickLookObject {
	NSMutableString *description = [[NSMutableString alloc] init];
	[description appendFormat:@"*********\n"];
	[description appendFormat:@"ID:  \t\t%lld (%@)\n", self.identifier, self.debugDescriptionType];
	[description appendFormat:@"Sec: \t\t%@\n", [self.inSectionRow.inSection localizedDisplayName]];
	[description appendFormat:@"Font:\t\t%@ (%f)\n", self.fontname, self.fontsize];
	[description appendFormat:@"*********"];
	return description;
}

@end
