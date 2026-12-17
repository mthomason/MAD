//
//  MADDocumentObjectDataReferenceBarcode.m
//  MAD
//
//  Created by Michael on 5/18/25.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADDocumentObjectDataReferenceBarcode.h"
#import "MADValueProvider.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqDocumentElementBarcode+Extras.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryField.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQuery.h"
#import "MADPrintPageRendererDataSource.h"
#import "MADReportFormatter.h"

#import <MADAPI/MADDatabase.h>

#import <Foundation/NSString.h>

@interface MADDocumentObjectDataReferenceBarcode ()

@property (nonatomic, readonly) RptqDocumentElementBarcode *item;

@end

@implementation MADDocumentObjectDataReferenceBarcode

@dynamic item;
@dynamic fieldKey1;
@dynamic fieldKey2;
@dynamic barcode;

- (id <MADBarcodeProtocol>)barcode {
	return self.item;
}

- (BOOL)usesStaticInput1 {
	return self.item.useStaticInput1 || self.item.referencesField1 == nil;
}

- (BOOL)usesStaticInput2 {
	return self.item.useStaticInput2 || self.item.referencesField2 == nil;
}

- (NSString *)staticInput1 {
	return self.item.inputStatic1 ?: @"";
}

- (NSString *)staticInput2 {
	return self.item.inputStatic2 ?: @"";
}

- (NSString *)fieldKey1 {
	return [self valueFieldKeyForQueryField: self.item.referencesField1];
}

- (NSString *)fieldKey2 {
	return [self valueFieldKeyForQueryField: self.item.referencesField2];
}

- (NSString *)formattedStringForValue1:(id)value {
	return [self.item formattedString: self.item.referencesField1.databaseSchemaField.dataType
							 forValue: value];
}

- (NSString *)formattedStringForValue2:(id)value {
	return [self.item formattedString: self.item.referencesField2.databaseSchemaField.dataType
							 forValue: value];
}

@end
