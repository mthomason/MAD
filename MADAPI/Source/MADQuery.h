//
//  MADQuery.h
//  MAD
//
//  Created by Michael Thomason on 3/18/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADAPI_Reports_MTQuery_h
#define MADAPI_Reports_MTQuery_h

#import <Foundation/NSObject.h>
#import <MADFoundation/MADDataType.h>

#pragma mark Types of specific paramamters accepted for each query

@protocol MADDataProtocol;

extern NSString * const MADQueryKeyPredicateColumn;
extern NSString * const MADQueryKeyPredicateValue;
extern NSString * const MADIdentifierROWID;

@class NSMutableArray, NSMutableDictionary, MADCredential, MADDatabase, MADDataTable;

@protocol MADQueryDataBindingProtocol <NSObject>
	@property (nonatomic, strong) NSMutableArray *binaryBindings;
@end

@protocol MADQueryFieldKeysProtocol <NSObject>
	@property (nonatomic, readwrite, strong) NSMutableDictionary <NSString *, id> *fields;
	@property (nonatomic, strong) NSMutableArray *fieldKeys;
@end

@protocol MADQueryColumnsProtocol <NSObject>
	@property (nonatomic, strong) NSDictionary *columns;            //MADDataColumns by key
@end

@protocol MADQueryDataTableProtocol <NSObject>
	@property (nonatomic, strong) MADDataTable *dataTable;
@end
@protocol MADQueryResultDataTypeProtocol <NSObject>
	@property (nonatomic, readonly) MADDataType resultDataType;
@end
@protocol MADQueryDatabaseRangeProtocol <NSObject>
	@property (nonatomic, assign) NSUInteger limit;
	@property (nonatomic, assign) NSUInteger offset;
@end
@protocol MADQueryDatabaseProtocol <NSObject>
	@property (nonatomic, strong) MADDatabase *database;
@end

@protocol MADQueryDataDelegateProtocol <NSObject>
	@property (nonatomic, weak) id <MADDataProtocol> dataDelegate;
@end

@protocol MADQueryCredentialProtocol <NSObject>
	@property (nonatomic, copy) MADCredential *credential;
@end

@protocol MADQueryUpdatableProtocol <NSObject>
	- (void)update;
@end

@interface MADQuery : NSObject

	- (instancetype)initWithObject:(id)object;

	- (NSString *)getSql:(NSError * __autoreleasing *)error;

	@property (nonatomic, readonly) BOOL returnsResults;
	@property (nonatomic, readonly) BOOL partOfTransactionSet;

@end

@interface MADQuery (MADQueryFieldKeysProtocol)    //Intended for use by MADQuery subclasses only

	- (NSString *)fieldKeyForIndex:(NSUInteger)index;

@end

@interface MADQuery (MADQueryDatabaseProtocol)    //Intended for use by MADQuery subclasses only

	- (NSString *)getSql:(MADDatabase *)database error:(NSError * __autoreleasing *)error;
	- (NSString *)fieldKeyForIndex:(NSUInteger)index;

@end

#endif
