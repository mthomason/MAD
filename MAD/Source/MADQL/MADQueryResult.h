//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQueryResult.h
//  MAD
//
//  A typed, ordered tabular result independent of any document, layout or
//  exporter.  The standalone MADQL executor returns one; the CLI's row writers
//  and JSON envelope read it.  Values keep their type: exact decimals are
//  strings, instants are RFC 3339 strings, binary is NSData, NULL is NSNull.
//

#ifndef MAD_MADQueryResult_h
#define MAD_MADQueryResult_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADQueryValueKind) {
	MADQueryValueKindNull = 0,
	MADQueryValueKindInteger,
	MADQueryValueKindNumber,
	MADQueryValueKindText,
	MADQueryValueKindBoolean,
	MADQueryValueKindDate,
	MADQueryValueKindTime,
	MADQueryValueKindTimestamp,
	MADQueryValueKindBinary,
	MADQueryValueKindUnknown,
};

FOUNDATION_EXPORT NSString *MADQueryValueTypeName(MADQueryValueKind kind);
FOUNDATION_EXPORT NSString *MADQueryValueEncodingName(MADQueryValueKind kind);

/// Formats a decimal string at the declared positive scale.  Shorter fractions
/// gain trailing zeros; digits beyond the declared scale are rounded half away
/// from zero (for example a binary REAL artifact 1158.3799999999999 becomes
/// 1158.38).  Rounding is exact decimal-string arithmetic; text that is not a
/// decimal number is returned unchanged.  A scale of zero or less is unchanged.
FOUNDATION_EXPORT NSString *MADQueryStringAtScale(NSString *text, int16_t scale);

/// One result column.  `key` is the program's output key and is unique within a
/// result; `name` is the author-facing name (the key unless a label is given).
@interface MADQueryColumn : NSObject <NSCopying>

- (instancetype)initWithKey:(NSString *)key
					   name:(NSString *)name
					   kind:(MADQueryValueKind)kind;
/// The designated initializer: the same, carrying the source's declared
/// decimal scale.  A Number column with a positive scale renders exact
/// decimal strings at that scale.
- (instancetype)initWithKey:(NSString *)key
					   name:(NSString *)name
					   kind:(MADQueryValueKind)kind
					  scale:(int16_t)scale NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (readonly, copy, nonatomic) NSString *key;
@property (readonly, copy, nonatomic) NSString *name;
@property (readonly, nonatomic) MADQueryValueKind kind;

/// The source's declared decimal scale, or 0 when it declares none.
@property (readonly, nonatomic) int16_t scale;

/// The invariant machine type name: Integer, Number, String, Boolean, Date,
/// Time, Timestamp, Binary, Unknown.
@property (readonly, copy, nonatomic) NSString *typeName;

/// The JSON/value encoding: number, decimal-string, string, boolean, base64.
@property (readonly, copy, nonatomic) NSString *encoding;

/// The JSON-shaped value for one cell: NSNull, NSNumber, NSString or NSData.
/// Exact decimals and integers outside the safe JSON range become strings; the
/// caller decides how to serialize, this method returns the canonical value.
- (id)machineValueForValue:(nullable id)value;

@end

/// Lazy row storage behind a result.  Row indexes are zero-based and below the
/// source's `rowCount`; each row holds values in column order.
@protocol MADQueryResultRowSource <NSObject>
- (NSUInteger)rowCount;
/// Returns the row, or nil when the index is out of range or the backing
/// storage could not be read.  A source that can fail should also implement
/// `rowReadError` so callers can distinguish a read failure from end of data.
- (nullable NSArray *)rowAtIndex:(NSUInteger)index;
@optional
/// A value-free error describing the most recent failed row read, if any.
- (nullable NSError *)rowReadError;
@end

/// An ordered result.  `rowCount` is the total when the executor knows it and
/// `rows.count` otherwise; `truncated` says rows were withheld by a limit.
@interface MADQueryResult : NSObject

- (instancetype)initWithColumns:(NSArray<MADQueryColumn *> *)columns
						   rows:(NSArray<NSArray *> *)rows
					   rowCount:(NSUInteger)rowCount
					  truncated:(BOOL)truncated;

/// A result backed by a row source read on demand.  The source's `rowCount`
/// is the returned row count; `rowCount` is the full result's row count.  A
/// source may own temporary storage (for example the private SQLite result
/// workspace); materializing `rows` releases the source and its storage, and
/// the source is released when the result is deallocated.
- (instancetype)initWithColumns:(NSArray<MADQueryColumn *> *)columns
					   rowCount:(NSUInteger)rowCount
					  rowSource:(id<MADQueryResultRowSource>)rowSource
					  truncated:(BOOL)truncated;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (readonly, copy, nonatomic) NSArray<MADQueryColumn *> *columns;
/// Materializes every returned row for callers that need the whole array.
/// Callers that visit large results should use `rowAtIndex:` instead.  Raises
/// `NSInternalInconsistencyException` if a row source returns nil for an index
/// inside its declared count.
@property (readonly, copy, nonatomic) NSArray<NSArray *> *rows;
@property (readonly, nonatomic) NSUInteger rowCount;
@property (readonly, nonatomic) NSUInteger returned;
@property (readonly, nonatomic) BOOL truncated;

/// One returned row, or nil when `index` is out of range or its backing
/// storage could not be read.  Does not force a lazy result to materialize
/// its other rows.  After a nil result for an in-range index, `rowReadError`
/// describes the storage/read failure when one is available.
- (nullable NSArray *)rowAtIndex:(NSUInteger)index;

/// The value-free error for the most recent failed row read, or nil when no
/// read failure has occurred.  Callers that use `rowAtIndex:` must check this
/// after a nil row inside `returned` instead of treating the row as absent.
- (nullable NSError *)rowReadError;

/// The published generation token when the result came from a document cache.
@property (copy, nonatomic, nullable) NSString *generation;

/// The column index for a key, or NSNotFound.
- (NSUInteger)indexOfColumnWithKey:(NSString *)key;

@end

NS_ASSUME_NONNULL_END

#endif
