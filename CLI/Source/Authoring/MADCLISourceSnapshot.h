//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLISourceSnapshot.h
//  mad
//
//  Snapshot v1: a versioned, non-secret capture of one source's catalog.  It is
//  evidence of past metadata, never authorization to connect; a save or a
//  compare consumes it offline.  The shape follows revision 6: qualified names
//  are arrays, time is UTC, and unavailable metadata is distinguished from a
//  known empty set by the `complete` and `constraintsCaptured` flags.
//

#ifndef MAD_MADCLISourceSnapshot_h
#define MAD_MADCLISourceSnapshot_h

#import <Foundation/Foundation.h>

#import <MAD/MADQLSource.h>
#import <MADFoundation/MADDataType.h>

@class MADCredential;

NS_ASSUME_NONNULL_BEGIN

@interface MADCLISnapshotField : NSObject

@property (copy, nonatomic) NSString *name;
@property (nonatomic) MADDataType dataType;
@property (nonatomic) int16_t nativeType;
@property (nonatomic) int64_t width;
@property (nonatomic) int16_t scale;
@property (nonatomic) BOOL primaryKey;
/// `unknown` is represented by nil, never by a guessed NO.
@property (strong, nonatomic, nullable) NSNumber *nullable;
@property (copy, nonatomic, nullable) NSString *collation;

/// The stable machine name: "String", "Integer", "Number", "Date", ...
@property (readonly, copy, nonatomic) NSString *typeName;

- (NSDictionary *)JSONObject;

@end

@interface MADCLISnapshotTable : NSObject

/// The qualified name.  A one-element array is an unqualified table name.
@property (copy, nonatomic) NSArray<NSString *> *name;
@property (copy, nonatomic) NSString *kind;			// table, view
@property (copy, nonatomic) NSArray<MADCLISnapshotField *> *fields;
@property (copy, nonatomic) NSArray<NSDictionary *> *uniqueKeys;
@property (copy, nonatomic) NSArray<NSDictionary *> *foreignKeys;

@property (readonly, copy, nonatomic) NSString *displayName;	// components joined with "."
- (nullable MADCLISnapshotField *)fieldNamed:(NSString *)name;
- (NSDictionary *)JSONObject;

@end

@interface MADCLISourceSnapshot : NSObject

@property (nonatomic) NSInteger version;
@property (copy, nonatomic) NSString *capturedAt;		// RFC 3339 UTC
@property (copy, nonatomic) NSString *logicalName;
@property (copy, nonatomic) NSString *driverToken;
@property (copy, nonatomic, nullable) NSString *host;
@property (nonatomic) NSInteger port;
@property (copy, nonatomic, nullable) NSString *database;
@property (copy, nonatomic, nullable) NSString *instance;
@property (copy, nonatomic, nullable) NSString *filePath;
@property (copy, nonatomic) NSString *endpointSha256;
@property (copy, nonatomic) NSArray<MADCLISnapshotTable *> *tables;
@property (nonatomic) BOOL complete;				// every table's fields were readable
@property (nonatomic) BOOL constraintsCaptured;	// unique/foreign keys are real, not empty placeholders
@property (copy, nonatomic) NSString *identifierCase;	// preserve, lower, upper
@property (copy, nonatomic) NSString *quoting;			// double, backtick, bracket

- (instancetype)initWithJSONObject:(NSDictionary *)object error:(NSError **)error;
- (NSDictionary *)JSONObject;
- (nullable MADCLISnapshotTable *)tableNamed:(NSArray<NSString *> *)name;

/// Connects once, reads metadata only (no data SELECT), captures the source,
/// and closes.  `credential` is required for a password-bearing source.
+ (nullable instancetype)captureSource:(MADQLSourceDescriptor *)source
							credential:(nullable MADCredential *)credential
								 error:(NSError * _Nullable * _Nullable)error;

/// Builds the snapshot from already-read engine objects.  Used by tests and by
/// a caller that has a live catalog in hand.
+ (instancetype)snapshotWithSource:(MADQLSourceDescriptor *)source
							 tables:(NSArray<NSDictionary *> *)tables
						   complete:(BOOL)complete;

@end

/// Reads a snapshot file's bytes strictly: one UTF-8 JSON object, no trailing
/// data, a supported version, and no duplicate keys or unknown top-level shape.
FOUNDATION_EXPORT MADCLISourceSnapshot * _Nullable
MADCLISnapshotFromData(NSData *data, NSError * _Nullable * _Nullable error);

/// The stable reverse mapping for `MADCLISnapshotField.typeName`.
FOUNDATION_EXPORT MADDataType MADCLIDataTypeFromStableName(NSString *name);

NS_ASSUME_NONNULL_END

#endif
