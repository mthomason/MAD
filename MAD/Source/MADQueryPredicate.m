//
//  MADQueryPredicate.m
//  MAD
//
//  Created by Michael Thomason on 6/9/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADQueryPredicate.h"
#import <Foundation/NSString.h>

#import <MADFoundation/MADDataType.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import "RptqQueryTable.h"
#import "RptqQueryField.h"

#import "RptqQueryPredicate.h"

#import "RptqDatabaseSchemaField.h"

#import "RptqQueryTable+Extras.h"
#import "RptqQueryPredicate+Extras.h"


@interface MADQueryPredicate ()

    @property (nonatomic, readwrite, strong) NSString *sql;

@end

@implementation MADQueryPredicate

static BOOL MADPredicateIsSQLite(MADDatabase *database) {
    return [database isKindOfClass:[MADDatabaseSqlite3 class]];
}

// Exact-decimal columns in SQLite are stored as canonical TEXT with the MAD_DECIMAL
// collation.  A bare numeric literal is compared through SQLite's TEXT/NUMERIC
// affinity and byte order (so 40.00 does not equal 40 and "1234..." sorts below
// "40"), whereas the materialized/local path compares decimal values numerically.
// Route SQLite Decimal comparisons through the driver's mad_decimal_compare()
// scalar so source predicates use the same exact semantics.
static NSString *MADPredicateDecimalComparison(NSString *left, NSString *right, NSString *symbol) {
    return [NSString stringWithFormat:@"mad_decimal_compare(%@, %@) %@ 0", left, right, symbol];
}


- (instancetype)initWithQueryPredicates:(NSSet <RptqQueryPredicate *> *)queryPredicates
                            andDatabase:(MADDatabase *)database {
    return [self initWithQueryPredicates: queryPredicates fieldResolver: nil andDatabase: database];
}

- (instancetype)initWithQueryPredicates:(NSSet <RptqQueryPredicate *> *)queryPredicates
                          fieldResolver:(NSString * _Nullable (^)(RptqQueryField *field))fieldResolver
                            andDatabase:(MADDatabase *)database {
    if (self = [super init]) {

        NSMutableString *result = [[NSMutableString alloc] initWithString:@""];
        NSUInteger loopCounter = 0;

        for (RptqQueryPredicate *queryPredicate in queryPredicates) {

            if (loopCounter == 0) {
                [result appendString:@"\nWHERE\n"];
            } else {
                [result appendString:@" AND \n"];
            }

            NSString *leftValue = nil;

            if (queryPredicate.hasLeftField != nil) {

                RptqQueryField *leftField = queryPredicate.hasLeftField;
                if (fieldResolver != nil) {
                    leftValue = fieldResolver(leftField);
                } else {
                    NSString *leftTableName = [leftField.inQueryTable queryAlias];
                    leftValue = [database queryKey: leftField.databaseSchemaField.name table: leftTableName];
                }

            } else if (queryPredicate.leftFieldID != nil) {

                leftValue = queryPredicate.leftFieldID;

            }

            NSString *rightValue = nil;

            if (queryPredicate.hasRightField != nil) {

                RptqQueryField *rightField = queryPredicate.hasRightField;
                if (fieldResolver != nil) {
                    rightValue = fieldResolver(rightField);
                } else {
                    NSString *rightTableName = [rightField.inQueryTable queryAlias];
                    rightValue = [database queryKey: rightField.databaseSchemaField.name table: rightTableName];
                }

            } else if (queryPredicate.rightFieldID != nil) {

                RptqQueryField *leftField = queryPredicate.hasLeftField;
                MADDataType dataType = leftField.databaseSchemaField.dataType;

                // Despite the name, -rightFieldID holds the user's typed value, not an id.
                // A number is already a valid SQL literal; anything else has to be quoted
                // and escaped the way the database in use reads, which is what
                // -newSafeLiteral: is for.  It used to be @"\"%@\"" -- a double quote, which
                // SQL reads as a *name*: the filter read as a reference to a column called
                // London.  See docs/project/registers/BUGS.md.
                NSString *rightFieldID = queryPredicate.rightFieldID;
                rightValue = [MADDatabaseField isNumeric:dataType] ? rightFieldID :
                [database newSafeLiteral: rightFieldID];
            }
            NSString *symbolForComparson = [queryPredicate symbolForComparson];
            RptqQueryField *leftField = queryPredicate.hasLeftField;
            BOOL exactSQLiteDecimal = MADPredicateIsSQLite(database) &&
                leftField != nil &&
                leftField.databaseSchemaField.dataType == MADDataTypeDecimal;
            if (exactSQLiteDecimal) {
                BOOL rightIsDecimalField = queryPredicate.hasRightField != nil &&
                    queryPredicate.hasRightField.databaseSchemaField.dataType == MADDataTypeDecimal;
                BOOL rightIsValue = queryPredicate.hasRightField == nil && queryPredicate.rightFieldID != nil;
                if (rightIsDecimalField) {
                    [result appendFormat:@"\t(%@)", MADPredicateDecimalComparison(leftValue, rightValue, symbolForComparson)];
                } else if (rightIsValue) {
                    // The filter value is a user-entered exact decimal; quote it so the
                    // scalar parses the exact text rather than a binary REAL literal.
                    NSString *decimalLiteral = [database newSafeLiteral:queryPredicate.rightFieldID];
                    [result appendFormat:@"\t(%@)", MADPredicateDecimalComparison(leftValue, decimalLiteral, symbolForComparson)];
                } else {
                    [result appendFormat:@"\t(%@ %@ %@)", leftValue, symbolForComparson, rightValue];
                }
            } else {
                [result appendFormat:@"\t(%@ %@ %@)", leftValue, symbolForComparson, rightValue];
            }

            loopCounter++;
        }
        self.sql = result;

    }
    return self;
}

@end
