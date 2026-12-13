//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLCheck.h
//  MAD
//
//  Static semantics for a parsed MADQL program.  With no catalog the check is
//  purely structural: a leaf's physical fields are pending, never certified.
//  With a live catalog the leaf tables and fields are checked and the output
//  types are known.
//

#ifndef MAD_MADQLCheck_h
#define MAD_MADQLCheck_h

#import <Foundation/Foundation.h>
#import "MADQLProgram.h"
#import "MADQLSource.h"

NS_ASSUME_NONNULL_BEGIN

@interface MADQLCheckedProgram : NSObject
@property (strong, nonatomic) MADQLProgram *program;
@property (copy, nonatomic) NSArray<MADQLQuery *> *orderedQueries;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings;
/// Known output columns per query; a column whose kind is Unknown is pending.
@property (copy, nonatomic) NSDictionary<NSString *, NSArray<MADQueryColumn *> *> *columnsByQuery;
@property (copy, nonatomic) NSArray<NSString *> *warnings;
@property (copy, nonatomic) NSArray<MADQLDiagnostic *> *diagnostics;
@property (readonly, nonatomic) BOOL succeeded;
@property (nonatomic) BOOL catalogChecked;
@end

@interface MADQLChecker : NSObject

/// `bindings` may be nil for a pure structural check.  `catalog` may be nil;
/// when present every declared source must resolve to a catalog entry.
+ (MADQLCheckedProgram *)checkProgram:(MADQLProgram *)program
							 bindings:(nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
							  catalog:(nullable id<MADQLSourceCatalog>)catalog;

@end

/// Maps one of the engine's MADDataType names to a result kind.  The name is
/// taken from MADDataType (for example "MADDataTypeDecimal"); a driver-specific
/// type string that does not match yields Unknown.
FOUNDATION_EXPORT MADQueryValueKind MADQueryValueKindForTypeName(NSString *typeName);

NS_ASSUME_NONNULL_END

#endif
