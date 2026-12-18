//
//  RptqQueryField+CoreDataClass.m
//  MAD
//
//  Created by Michael on 1/29/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "RptqQueryField.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqDocumentElementBarcode.h"
#import "RptqDocumentElementImage.h"
#import "RptqDocumentElementLabelDataField.h"
#import "RptqQueryGroup.h"
#import "RptqQueryLinks.h"
#import "RptqQueryPredicate.h"
#import "RptqQuerySort.h"
#import "RptqQueryTable.h"
@implementation RptqQueryField

@end

@implementation RptqQueryField (CoreDataProperties)


@dynamic identifier;
@dynamic databaseSchemaField;
@dynamic outputIndex;
@dynamic outputKey;
@dynamic inAggregateObject;
@dynamic inBarcodeField1;
@dynamic inBarcodeField2;
@dynamic inDataObject;
@dynamic inFieldImage;
@dynamic inQueryGroup;
@dynamic inQueryLinkLeft;
@dynamic inQueryLinkRight;
@dynamic inQueryPredicateLeft;
@dynamic inQueryPredicateRight;
@dynamic inQuerySort;
@dynamic inQueryTable;

@end
