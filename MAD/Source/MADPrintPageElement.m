//
//  MADPrintPageElement.m
//  MAD
//
//  Created by Michael Thomason on 6/5/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADVisiblePageAggregateScheduler.h"
#import "MADPrintPageElement.h"
#import "MADDocumentObjectDataReference.h"
#import "MADImageResource.h"
#import "MADValueProvider.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqDocumentElementImage.h"
#import "RptqDocumentElementImage+Extras.h"
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import "MADPrintPageRendererDataSource.h"
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADAggregateDiagnostics.h>

#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>

#include <TargetConditionals.h>
#if defined(__APPLE__) && TARGET_OS_IPHONE
#import <UIKit/UIImage.h>
#import <UIKit/NSStringDrawing.h>
#elif defined(__APPLE__) && TARGET_OS_OSX
#import <AppKit/AppKit.h>
#else
// No UIKit: the element family is still the render half's shape everywhere -- a
// format reads the text these classes resolve -- but nothing draws, so the image
// is a type nothing hands over (the walk passes no drawing block).
@class UIImage;
#endif

@interface MADPrintPageElement ()
@property (readwrite, nonatomic, strong) NSError *renderError;
@end

@interface MADPrintPageElementText()
@property (readwrite, nonatomic, weak) MADDocumentObjectDataReference *definition;
@end

@interface MADPrintPageElementImage ()
@property (nonatomic, strong) MADReferenceImage *image;
@property (nonatomic, strong, nullable) MADStaticImageResource *staticImageResource;
@property (nonatomic, strong, nullable) NSNumber *imageElementIdentifier;
@end


@implementation MADPrintPageElement

- (instancetype)initWithDefinition:(__kindof MADDocumentObjectDataReference *)definition {
	if (self = [super init]) { }
	return self;
}

- (void)drawInRect:(CGRect)rect { }

@end

@implementation MADPrintPageElementText

- (instancetype)initWithDefinition:(MADDocumentObjectDataReference *)definition {
	if (self = [super init]) {
		_definition = definition;
	}
	return self;
}

- (void)drawInRect:(CGRect)rect {
#if __APPLE__
	NSDictionary <NSString *, id> *fontAttributes = [self.definition fontAttributes];
	[self.text drawWithRect: rect
					options: NSStringDrawingUsesLineFragmentOrigin
				 attributes: fontAttributes
					context: nil];
#else
	// Nothing draws off Apple: the page walk runs with no drawing block there
	// (MADReportPageBuilder), and the text this would have drawn is the line the
	// walk hands a format.
#endif
}

@end

static void MADPrintPageElementResolveText(MADPrintPageElementText *element,
										   __kindof MADDocumentObjectDataReference *definition,
										   id <MADValueProvider> provider);

@implementation MADPrintPageElementTextStatic

- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceLabelStatic *)definition {
	if (self = [super initWithDefinition:definition]) {
		MADPrintPageElementResolveText(self, definition, (id <MADValueProvider>)definition);
	}
	return self;
}

- (void)drawInRect:(CGRect)rect {
	[super drawInRect:rect];
}

@end

NSError * _Nullable MADPrintPageElementDataError(NSError * _Nullable source,
												  MADDocumentObjectDataReference * _Nullable definition,
												  NSString * _Nullable fieldKey) {
	if (source == nil) return nil;
	NSMutableDictionary *info = [source.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	NSInteger code = source.code;
	if (![source.domain isEqualToString:MADReportRenderErrorDomain]) {
		info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The report element's data could not be read.",
			@"Error when a report element's row or column value cannot be read.");
		NSString *reason = source.localizedDescription;
		if (reason.length == 0) reason = source.localizedFailureReason;
		if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
		info[NSUnderlyingErrorKey] = source;
		code = MADReportRenderErrorPageBuildFailed;
	}
	if (definition.item != nil) info[MADReportRenderElementIdentifierErrorKey] = @(definition.item.identifier);
	info[MADReportRenderPageIndexErrorKey] = @(definition.pageIndex);
	if (fieldKey.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldKey;
	info[MADReportRenderOperationErrorKey] = @"data";
	return [NSError errorWithDomain:MADReportRenderErrorDomain code:code userInfo:info];
}

// The shared resolution-to-display path for a text element: resolve the raw
// value through the provider contract, then format it in a separate operation.
// A read failure becomes the element's renderError and leaves the text empty.
static void MADPrintPageElementResolveText(MADPrintPageElementText *element,
										   __kindof MADDocumentObjectDataReference *definition,
										   id <MADValueProvider> provider) {
	NSError * __autoreleasing error = nil;
	id rawValue = nil;
	MADValueResolutionStatus status = [provider resolveValueWithError: &error value: &rawValue];
	if (status == MADValueResolutionStatusFailure) {
		NSString *fieldKey = nil;
		if ([provider respondsToSelector: @selector(valueFieldKey)]) {
			fieldKey = [provider valueFieldKey];
		}
		element.renderError = MADPrintPageElementDataError(error, definition, fieldKey);
		element.text = @"";
		return;
	}
	if (status == MADValueResolutionStatusAbsent) {
		// Design preview only: an absent field is distinct from SQL NULL and an
		// empty string, and is shown as an explicit placeholder instead of a blank.
		// A missing row or key in final rendering keeps the characterised blank.
		NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = definition.datasource;
		BOOL preview = NO;
		if ([datasource respondsToSelector: @selector(isDesignPreviewMode)]) {
			preview = [(id)datasource isDesignPreviewMode];
		}
		if (preview) {
			NSString *fieldKey = nil;
			if ([provider respondsToSelector: @selector(valueFieldKey)]) {
				fieldKey = [provider valueFieldKey];
			}
			NSString *placeholder = fieldKey.length > 0
				? [NSString localizedStringWithFormat:
					NSLocalizedString(@"[Missing field: %@]", @"Design preview placeholder for a field absent from the prior result rows; %@ is the result column key."),
					fieldKey]
				: NSLocalizedString(@"[Missing field]", @"Design preview placeholder for an unbound data field.");
			element.text = [placeholder copy];
			return;
		}
	}
	NSString *text = @"";
	if (status == MADValueResolutionStatusValue) {
		text = [provider formattedStringForValue: rawValue] ?: @"";
	}
	element.text = [text copy];
}

@implementation MADPrintPageElementTextDynamic

- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceLabelDynamic *)definition {
	if (self = [super initWithDefinition:definition]) {
		MADPrintPageElementResolveText(self, definition, (id <MADValueProvider>)definition);
	}
	return self;
}

- (void)drawInRect:(CGRect)rect {
	[super drawInRect:rect];
}

@end

static NSError *MADPrintPageElementImageError(NSError *source,
											  MADDocumentObjectDataReference *definition) {
	if (source == nil) return nil;
	NSMutableDictionary *info = [source.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The image element's picture could not be decoded.",
		@"Error when an image element's stored PNG data cannot be decoded.");
	NSString *reason = source.localizedFailureReason;
	if (reason.length == 0) reason = source.localizedDescription;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	info[NSUnderlyingErrorKey] = source;
	if (definition.item != nil) info[MADReportRenderElementIdentifierErrorKey] = @(definition.item.identifier);
	info[MADReportRenderPageIndexErrorKey] = @(definition.pageIndex);
	info[MADReportRenderOperationErrorKey] = @"image";
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:MADReportRenderErrorPageBuildFailed
						   userInfo:info];
}

static NSError *MADFieldImageError(MADFieldImageErrorCode code, NSString *description, NSString *reason, NSError *cause) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description ?: @"The field image value could not be used.";
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	if (cause != nil) info[NSUnderlyingErrorKey] = cause;
	return [NSError errorWithDomain: MADFieldImageErrorDomain code: code userInfo: info];
}

static NSError *MADPrintPageElementFieldImageError(NSError *source,
												   MADDocumentObjectDataReference *definition,
												   NSString *fieldKey) {
	if (source == nil) return nil;
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = source.localizedDescription;
	NSString *reason = source.localizedFailureReason;
	if (reason.length == 0) reason = source.localizedDescription;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	info[NSUnderlyingErrorKey] = source;
	if (definition.item != nil) info[MADReportRenderElementIdentifierErrorKey] = @(definition.item.identifier);
	info[MADReportRenderPageIndexErrorKey] = @(definition.pageIndex);
	if (fieldKey.length > 0) info[MADReportRenderFieldKeyErrorKey] = fieldKey;
	info[MADReportRenderOperationErrorKey] = @"image";
	return [NSError errorWithDomain: MADReportRenderErrorDomain
							   code: MADReportRenderErrorPageBuildFailed
						   userInfo: info];
}

@implementation MADPrintPageElementImage

- (void)dealloc {
	_image = nil;
	_staticImageResource = nil;
}

- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceImage *)definition {
	if (self = [super init]) {
		if (definition == nil) return self;
		RptqDocumentElementImage *item = (RptqDocumentElementImage *)definition.item;
		if ([item respondsToSelector: @selector(identifier)]) {
			_imageElementIdentifier = @(item.identifier);
		}
		MADImageResourceStore *store = definition.imageResourceStore;
		if (store == nil) {
#if defined(__APPLE__)
			store = [[MADImageResourceStore alloc] initWithBackend: MADImageResourceBackendApple];
#else
			store = [[MADImageResourceStore alloc] initWithBackend: MADImageResourceBackendCairo];
#endif
		}
		int16_t presentation = [item respondsToSelector: @selector(presentation)] ? item.presentation : 0;
		RptqQueryField *boundField = [item respondsToSelector: @selector(referencesField)] ? item.referencesField : nil;
		BOOL fieldBacked = presentation == MADImageElementPresentationFieldPNG ||
			(presentation == MADImageElementPresentationEmbedded && boundField != nil);
		if (presentation != MADImageElementPresentationEmbedded &&
			presentation != MADImageElementPresentationFieldPNG) {
			NSError *error = MADFieldImageError(MADFieldImageErrorUnsupportedPresentation,
				NSLocalizedString(@"The image element's presentation is not supported.", @"Error when an image element's persisted presentation value is unknown."),
				[NSString stringWithFormat:
					NSLocalizedString(@"The image element declares presentation %d, which this build cannot render.", @"Failure reason naming an unsupported image presentation value."),
					(int)presentation], nil);
			self.renderError = MADPrintPageElementFieldImageError(error, definition, nil);
			self.image = nil;
			return self;
		}
		if (fieldBacked) {
			RptqQueryField *field = boundField;
			NSString *fieldKey = [definition valueFieldKeyForQueryField: field];
			if (field == nil || fieldKey.length == 0) {
				NSError *error = MADFieldImageError(MADFieldImageErrorMissingBinding,
					NSLocalizedString(@"The image element has no field binding.", @"Error when a field-backed image element has no resolvable field binding."),
					NSLocalizedString(@"The element's presentation is field-backed PNG but its field binding did not resolve to a result column.", @"Failure reason when a field image has no binding."), nil);
				self.renderError = MADPrintPageElementFieldImageError(error, definition, nil);
				self.image = nil;
				return self;
			}
			NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = definition.datasource;
			if (datasource == nil) {
				NSError *error = MADFieldImageError(MADFieldImageErrorReadFailed,
					NSLocalizedString(@"The field image's value could not be read.", @"Error when a field-backed image has no data source."),
					NSLocalizedString(@"The element has no data source to read the field from.", @"Failure reason when a field image has no data source."), nil);
				self.renderError = MADPrintPageElementFieldImageError(error, definition, fieldKey);
				self.image = nil;
				return self;
			}
			NSError *readError = nil;
			NSDictionary *rowData = [datasource dataForRow: definition.detailRowId
													column: fieldKey
													 error: &readError];
			if (readError != nil) {
				NSError *error = MADFieldImageError(MADFieldImageErrorReadFailed,
					NSLocalizedString(@"The field image's value could not be read.", @"Error when a field-backed image's row read fails."),
					readError.localizedDescription, readError);
				self.renderError = MADPrintPageElementFieldImageError(error, definition, fieldKey);
				self.image = nil;
				return self;
			}
			id rawValue = nil;
			MADValueResolutionStatus status = MADResolveRowValue(rowData, fieldKey, &rawValue);
			if (status == MADValueResolutionStatusNull) {
				// SQL NULL leaves the element's geometry blank, with no error.
				self.image = nil;
				_staticImageResource = nil;
				return self;
			}
			if (status == MADValueResolutionStatusAbsent) {
				NSError *error = MADFieldImageError(MADFieldImageErrorValueAbsent,
					NSLocalizedString(@"The field image's configured field is unavailable.", @"Error when a field-backed image's result column is absent from the row."),
					[NSString stringWithFormat:
						NSLocalizedString(@"The configured field '%@' is not present in the row read.", @"Failure reason naming an absent field image column."),
						fieldKey], nil);
				self.renderError = MADPrintPageElementFieldImageError(error, definition, fieldKey);
				self.image = nil;
				return self;
			}
			if (![rawValue isKindOfClass: [NSData class]]) {
				NSError *error = MADFieldImageError(MADFieldImageErrorWrongType,
					NSLocalizedString(@"The field image's value is not binary data.", @"Error when a field-backed image's column value is not an NSData BLOB."),
					[NSString stringWithFormat:
						NSLocalizedString(@"The field returned %@ instead of binary data.", @"Failure reason naming the unexpected value class for a field image."),
						NSStringFromClass([rawValue class])], nil);
				self.renderError = MADPrintPageElementFieldImageError(error, definition, fieldKey);
				self.image = nil;
				return self;
			}
			NSError *resourceError = nil;
			MADStaticImageResource *resource = [store resourceForFieldPNGData: (NSData *)rawValue error: &resourceError];
			if (resourceError != nil) {
				self.renderError = MADPrintPageElementFieldImageError(resourceError, definition, fieldKey);
				self.image = nil;
				return self;
			}
			_staticImageResource = resource;
#if __APPLE__
			self.image = resource.nativeImage;
#else
			self.image = resource.encodedData;
#endif
			return self;
		}
		NSData *pngData = [item respondsToSelector: @selector(pngData)] ? item.pngData : nil;
		NSError *resourceError = nil;
		MADStaticImageResource *resource = [store resourceForPNGData: pngData error: &resourceError];
		if (resourceError != nil) {
			self.renderError = MADPrintPageElementImageError(resourceError, definition);
			self.image = nil;
			return self;
		}
		_staticImageResource = resource;
#if __APPLE__
		self.image = resource.nativeImage;
#else
		self.image = resource.encodedData;
#endif
	}
	return self;
}

- (void)drawInRect:(CGRect)rect {
#if __APPLE__
	[self.image drawInRect:rect];
#else
	(void)rect;
#endif
}

- (NSData *)renderedImageData {
	// The validated original PNG bytes, available on every platform for the
	// formats that carry image bytes (HTML, json-report token).  Apple native
	// drawing still uses self.image; an absent/empty placeholder stays nil.
	return self.staticImageResource.encodedData;
}

@end

@implementation MADPrintPageElementTextGroupKey

- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceGroupKey *)definition {
	if (self = [super initWithDefinition:definition]) {
		NSString *text = @"";
		if (definition == nil) {
			os_log_error(GetMadLog(), "MADPrintPageElementTextGroupKey (self: %p): initWithDefinition: - definition object is NIL.", self);
			self.text = text;
			return self;
		}
		NSString *fieldKey = definition.fieldKey;
		NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = definition.datasource;
		if (fieldKey.length > 0 && datasource != nil) {
			NSError * __autoreleasing error = nil;
			NSDictionary *rowData = [datasource dataForRow: definition.detailRowId
													column: fieldKey
													 error: &error];
			if (error != nil) {
				os_log_error(GetMadLog(), "MADPrintPageElementTextGroupKey (self: %p): row %lu column %@: %@",
							 self, (unsigned long)definition.detailRowId, fieldKey, error.localizedDescription);
				self.renderError = MADPrintPageElementDataError(error, definition, fieldKey);
				self.text = @"";
				return self;
			}
			id value = rowData[fieldKey];
			if (value != nil) {
				text = [definition formattedStringForValue: value] ?: @"";
			}
		}
		self.text = [text copy];
	}
	return self;
}

@end

static NSString *MADAggregateFunctionDisplayName(MTAggregateFunctionType functionType) {
	switch (functionType) {
		case MTAggregateFunctionTypeCount: return @"COUNT";
		case MTAggregateFunctionTypeFirst: return @"FIRST";
		case MTAggregateFunctionTypeLast: return @"LAST";
		case MTAggregateFunctionTypeMax: return @"MAX";
		case MTAggregateFunctionTypeMean: return @"AVG";
		case MTAggregateFunctionTypeMin: return @"MIN";
		case MTAggregateFunctionTypeSum: return @"SUM";
		default: return @"aggregate";
	}
}

static NSError *MADAggregateElementError(NSInteger code,
										 RptqDocumentElementAggregate *item,
										 NSUInteger pageIndex,
										 MTAggregateFunctionType functionType,
										 NSString *fieldKey,
										 NSString *description,
										 NSString *reason,
										 NSError *underlying) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	if (item != nil) info[MADReportRenderElementIdentifierErrorKey] = @(item.identifier);
	info[MADReportRenderPageIndexErrorKey] = @(pageIndex);
	info[MADReportRenderAggregateFunctionErrorKey] = MADAggregateFunctionDisplayName(functionType);
	if (fieldKey.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldKey;
	info[MADReportRenderOperationErrorKey] = @"aggregate";
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:code
						   userInfo:info];
}

static NSError *MADAggregateElementEnrichedError(NSError *source,
												 RptqDocumentElementAggregate *item,
												 NSUInteger pageIndex,
												 MTAggregateFunctionType functionType,
												 NSString *fieldKey) {
	if (source == nil) return nil;
	if ([source.domain isEqualToString:MADReportRenderErrorDomain] &&
		source.userInfo[MADReportRenderElementIdentifierErrorKey] != nil &&
		source.userInfo[MADReportRenderPageIndexErrorKey] != nil) {
		return source;
	}
	NSMutableDictionary *info = [source.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	if (item != nil) info[MADReportRenderElementIdentifierErrorKey] = @(item.identifier);
	info[MADReportRenderPageIndexErrorKey] = @(pageIndex);
	info[MADReportRenderAggregateFunctionErrorKey] = MADAggregateFunctionDisplayName(functionType);
	if (fieldKey.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldKey;
	info[MADReportRenderOperationErrorKey] = @"aggregate";
	NSInteger code = source.code;
	if (![source.domain isEqualToString:MADReportRenderErrorDomain]) {
		info[NSUnderlyingErrorKey] = source;
		if ([source.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
			source.code == MADDatabaseSqlite3ErrorValueUnrepresentable) {
			code = MADReportRenderErrorAggregateValueUnrepresentable;
		} else {
			code = MADReportRenderErrorAggregateQueryFailed;
		}
	}
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:code
						   userInfo:info];
}

@implementation MADPrintPageElementAggregate

- (instancetype)initWithDefinition:(MADDocumentObjectDataReferenceAggregate *)definition {
	if (definition != nil) {
		MAD_AGGREGATE_DIAG_INC(MADAggregateDiagnosticSlot(MADDiag_construction_report_sum,
			(int)definition.groupType, (int)definition.functionType));
	}
	if (!definition) {
		os_log_error(GetMadLog(), "MADPrintPageElementAggregate (self: %p): initWithDefinition: - definition object is NIL. Cannot proceed.", self);
	} else {
		if (![definition fieldKey] || [[definition fieldKey] length] == 0) {
			os_log_error(GetMadLog(), "MADPrintPageElementAggregate (self: %p): WARNING - definition (definition: %p) has NIL or EMPTY fieldKey: '%@'", self, definition, [definition fieldKey]);
		}
	}
	if (self = [super initWithDefinition:definition]) {
		NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = definition.datasource;
		
		if (!definition || !datasource) {
			os_log_error(GetMadLog(), "MADPrintPageElementAggregate (self: %p, definition: %p): Datasource is NIL in definition.", self, definition);
			self.text = NSLocalizedString(@"Error: No Datasource", @"Placeholder text on a report element whose query has no datasource.");
			self.renderError = MADAggregateElementError(MADReportRenderErrorAggregateDefinitionInvalid, definition.item, definition.pageIndex, definition.functionType, nil,
				NSLocalizedString(@"The aggregate element could not be rendered because it has no data source.", @"Error when an aggregate report element has no data source."),
				definition == nil
					? NSLocalizedString(@"The element has no definition.", @"Failure reason when an aggregate element has no definition.")
					: NSLocalizedString(@"The element's definition has no data source.", @"Failure reason when an aggregate element's definition has no data source."),
				nil);
			return self;
		}
		
		NSString *fieldKey = nil;
		NSError *definitionError = nil;
		if ([definition respondsToSelector: @selector(fieldKeyWithError:)]) {
			fieldKey = [definition fieldKeyWithError:&definitionError];
		} else {
			fieldKey = [definition fieldKey];
		}
		if (fieldKey.length == 0 || definitionError != nil) {
			if (definitionError == nil) {
				definitionError = MADAggregateElementError(MADReportRenderErrorAggregateDefinitionInvalid, definition.item, definition.pageIndex, definition.functionType, fieldKey,
					NSLocalizedString(@"The aggregate element could not be rendered because its field is unavailable.", @"Error when an aggregate element's field key cannot be resolved."),
					NSLocalizedString(@"The aggregate element does not identify a result field.", @"Failure reason when an aggregate element has no field key."),
					nil);
			} else {
				definitionError = MADAggregateElementEnrichedError(definitionError, definition.item, definition.pageIndex, definition.functionType, fieldKey);
			}
			self.renderError = definitionError;
			self.text = @"";
			return self;
		}
		
		NSArray <MADResult *> *groupKeys = @[];
		NSError *groupKeyError = nil;
		// Page and report aggregates do not read group keys; only a section
		// aggregate needs the row's group-key values, and a missing group must be
		// an error rather than an unfiltered whole-table aggregate.
		if (definition.groupType == MTAggregateGroupByTypeSection) {
			if ([datasource respondsToSelector: @selector(groupKeys:groupNumber:error:)]) {
				groupKeys = [datasource groupKeys:(int64_t)definition.detailRowId
									  groupNumber:definition.groupNumber
											error:&groupKeyError];
			} else {
				groupKeys = [datasource groupKeys:(int64_t)definition.detailRowId
									  groupNumber:definition.groupNumber];
			}
			if (groupKeyError != nil) {
				self.renderError = MADAggregateElementEnrichedError(groupKeyError, definition.item, definition.pageIndex, definition.functionType, fieldKey);
				self.text = @"";
				return self;
			}
		}
		
		__kindof NSObject <NSSecureCoding, NSCopying> *aggregateResult = nil;
		if (![definition calculateInMemory]) {
			
			NSArray <NSNumber *> *rowIDsForPage = nil;
			if (definition.groupType == MTAggregateGroupByTypePage) {
				rowIDsForPage = [datasource rowIDsForPage:definition.pageIndex];
			}
			NSError *aggregateError = nil;
			if ([datasource respondsToSelector: @selector(dataForRows:column:groups:function:groupBy:error:)]) {
				aggregateResult = [(id)datasource dataForRows: rowIDsForPage
													   column: fieldKey
													   groups: groupKeys
													 function: definition.functionType
													  groupBy: definition.groupType
														error: &aggregateError];
			} else {
				aggregateResult = [datasource dataForRows: rowIDsForPage
												   column: fieldKey
												   groups: groupKeys
												 function: definition.functionType
												  groupBy: definition.groupType];
			}
			if (aggregateError != nil) {
				self.renderError = MADAggregateElementEnrichedError(aggregateError, definition.item, definition.pageIndex, definition.functionType, fieldKey);
				self.text = @"";
				return self;
			}
			
		} else {
			NSArray <__kindof NSDictionary *> *dataForGroup = nil;
			NSDictionary *dataOfInterest = nil;
			NSError *aggregateError = nil;
			BOOL usedUnifiedFirstLast = NO;
			if ([datasource respondsToSelector: @selector(firstLastAggregateValueForField:function:scope:groupKeys:groupNumber:pageIndex:error:)]) {
				NSObject *value = [(id)datasource firstLastAggregateValueForField:fieldKey
					function:definition.functionType
					scope:definition.groupType
					groupKeys:groupKeys
					groupNumber:definition.groupNumber
					pageIndex:definition.pageIndex
					error:&aggregateError];
				if (aggregateError != nil) {
					self.renderError = MADAggregateElementEnrichedError(aggregateError, definition.item, definition.pageIndex, definition.functionType, fieldKey);
					self.text = @"";
					return self;
				}
				aggregateResult = (__kindof NSObject <NSSecureCoding, NSCopying> *)value;
				usedUnifiedFirstLast = YES;
			}
			if (usedUnifiedFirstLast) {
				// The data source evaluated and cached the typed value.
			} else switch (definition.groupType) {
				case MTAggregateGroupByTypeSection: {
					
					if ([datasource respondsToSelector: @selector(dataForGroups:groupID:error:)]) {
						dataForGroup = [(id)datasource dataForGroups: groupKeys groupID: definition.groupNumber error:&aggregateError];
					} else {
						dataForGroup = [datasource dataForGroups: groupKeys groupID: definition.groupNumber];
					}
					if (aggregateError == nil) {
					switch (definition.functionType) {
						case MTAggregateFunctionTypeFirst:
							dataOfInterest = (dataForGroup.count >= 1) ? dataForGroup.firstObject : @{fieldKey : @""};
							break;
						case MTAggregateFunctionTypeLast:
							dataOfInterest = (dataForGroup.count >= 1) ? dataForGroup.lastObject : @{fieldKey : @""};
							break;
						default:
							dataOfInterest = @{fieldKey : @""};
							break;
					}
					}
					break;
				}
				case MTAggregateGroupByTypePage: {
					
					switch (definition.functionType) {
							
						case MTAggregateFunctionTypeFirst:
							if ([datasource respondsToSelector: @selector(dataForRowPageFirst:error:)]) {
								dataOfInterest = [(id)datasource dataForRowPageFirst:definition.pageIndex error:&aggregateError];
							} else {
								dataOfInterest = [datasource dataForRowPageFirst:definition.pageIndex];
							}
							break;
							
						case MTAggregateFunctionTypeLast:
							if ([datasource respondsToSelector: @selector(dataForRowPageLast:error:)]) {
								dataOfInterest = [(id)datasource dataForRowPageLast:definition.pageIndex error:&aggregateError];
							} else {
								dataOfInterest = [datasource dataForRowPageLast:definition.pageIndex];
							}
							break;
							
						default:
							dataOfInterest = @{fieldKey : @""};
							break;
					}
					break;
				}
					
				case MTAggregateGroupByTypeReport: {
					
					switch (definition.functionType) {
							
						case MTAggregateFunctionTypeFirst:
							if ([datasource respondsToSelector: @selector(dataForRowReportFirst:)]) {
								dataOfInterest = [(id)datasource dataForRowReportFirst:&aggregateError];
							} else {
								dataOfInterest = [datasource dataForRowReportFirst];
							}
							break;
							
						case MTAggregateFunctionTypeLast:
							if ([datasource respondsToSelector: @selector(dataForRowReportLast:)]) {
								dataOfInterest = [(id)datasource dataForRowReportLast:&aggregateError];
							} else {
								dataOfInterest = [datasource dataForRowReportLast];
							}
							break;
							
						default:
							dataOfInterest = @{fieldKey : @""};
							break;
							
					}
					break;
				}
				default:
					break;
			}
			if (aggregateError != nil) {
				self.renderError = MADAggregateElementEnrichedError(aggregateError, definition.item, definition.pageIndex, definition.functionType, fieldKey);
				self.text = @"";
				return self;
			}
			if (!usedUnifiedFirstLast) aggregateResult = dataOfInterest[fieldKey];
		}
		
		if ([aggregateResult isKindOfClass:[MADVisiblePageAggregatePending class]]) {
			self.text = NSLocalizedString(@"Calculating…", @"Pending state shown in place of an aggregate value while the visible page computes it in the background.");
			self.renderError = nil;
			return self;
		}
		NSError *formatError = nil;
		NSString *formattedString = nil;
		if ([definition respondsToSelector: @selector(formattedStringForValue:error:)]) {
			formattedString = [definition formattedStringForValue: aggregateResult error:&formatError];
		} else {
			formattedString = [definition formattedStringForValue: aggregateResult];
		}
		if (formatError != nil) {
			self.renderError = MADAggregateElementEnrichedError(formatError, definition.item, definition.pageIndex, definition.functionType, fieldKey);
			self.text = @"";
			return self;
		}
		self.text = formattedString.copy;
		
	}
	return self;
}

- (void)drawInRect:(CGRect)rect {
	[super drawInRect:rect];
}

@end

