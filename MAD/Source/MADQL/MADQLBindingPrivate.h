//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLBindingPrivate.h
//  MAD
//
//  Internal finalization helper for immutable bound statements.  Not part of
//  the public MAD framework headers.
//

#ifndef MAD_MADQLBindingPrivate_h
#define MAD_MADQLBindingPrivate_h

#import "MADQLBinding.h"

NS_ASSUME_NONNULL_BEGIN

@interface MADQLBoundOrderKey (MADQLInternalFinalization)

/// Builds an execution-local order key from a parsed query order key when the
/// binder did not materialize one on the node.  The result is a normal
/// immutable bound order key; the caller must not mutate it.
+ (MADQLBoundOrderKey *)madql_boundOrderKeyFromQueryOrderKey:(MADQLOrderKey *)sourceKey;

@end

@interface MADQLBoundStatement (MADQLInternalFinalization)

/// Returns a new immutable bound statement equal to the receiver except that
/// every node ID reference, output identifier, lineage head, dependency,
/// set-operation operand, input upstream reference, order-key owner and
/// `columnsByNodeID` key is remapped through `nodeIDMapping` (old ID -> new ID).
/// Unmapped IDs are retained.  The receiver and its referenced AST are not
/// modified; shared AST and immutable metadata objects are reused.  Returns
/// nil and fills `error` when the mapping is malformed or would merge two
/// nodes under one ID.
- (nullable MADQLBoundStatement *)madql_boundStatementByRemappingNodeIDs:(NSDictionary<NSString *, NSString *> *)nodeIDMapping
																   error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
