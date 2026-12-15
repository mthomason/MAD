//
//  MADQueryCacheAggregateFunction.h
//  MAD
//
//  Created by Michael Thomason on 6/1/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MTQueryCacheAggregateFunction_h
#define Reports_MTQueryCacheAggregateFunction_h

#import <MADAPI/MADQuery.h>

@interface MADQueryCacheAggregateFunction : MADQuery <MADQueryDataBindingProtocol, MADQueryColumnsProtocol, MADQueryResultDataTypeProtocol>

@end

#endif
