//
//  MADLayoutRecord.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Portable, versioned per-page derived layout records stored in the `.madac`
//  SQLite layout namespace.  One record kind is the ordered page row-ID index,
//  the other is the ordered page section placement list.  The on-disk format is
//  fixed little-endian, has no native structure dumps or pointers, and carries
//  the dependency identity, page index, record length and an integrity checksum.
//
//  Record layout (all multi-byte integers little-endian):
//    offset  size  field
//    0       8     magic "MADPG001"
//    8       1     format version (1)
//    9       1     kind (1 = row-ID index, 2 = section layout)
//    10      2     flags (must be 0)
//    12      4     count (u32 entries)
//    16      8     pageIndex (u64, 0-based page the record belongs to)
//    24      8     identityHash (u64 FNV-1a of the layout dependency digest text)
//    32      8     checksum (u64 FNV-1a-64 over header bytes 8..31 and the payload)
//    40      ...   payload: count entries
//
//  Row-ID entry (8 bytes): signed 64-bit two's-complement row ID stored as its
//  exact little-endian bit pattern.  The formatter's page membership uses the
//  same 64-bit bit pattern as an unsigned NSUInteger; negative SQLite row IDs
//  therefore round-trip exactly.
//
//  Section entry (20 bytes):
//    offset  size  field
//    0       2     sectionType (signed i16; v1 accepts MADDocumentSectionType 0...7)
//    2       2     reserved (u16, must be 0)
//    4       8     groupLevel (u64; UINT64_MAX is the non-group sentinel)
//    12      8     rowID (signed i64 bit pattern of detailRowId)
//
//  Text encoding: the dependency identity digest is lower-case UTF-8 hexadecimal
//  and is stored in the SQLite manifest, not in page records.  Geometry is not
//  stored in these records: page layout geometry (size, margins, typography and
//  metrics) is part of the dependency identity and is recomputed from the
//  definition; changing it derives a different identity namespace.
//
//  Limits: records are at most MADLayoutRecordMaximumBytes (64 MiB), including
//  the 40-byte header.  Counts are checked with multiplication/addition overflow
//  checks before any allocation or indexing.

#ifndef MAD_MADLayoutRecord_h
#define MAD_MADLayoutRecord_h

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(uint8_t, MADLayoutRecordKind) {
	MADLayoutRecordKindRowIDs = 1,
	MADLayoutRecordKindSections = 2,
};

/// The section placement fields of one decoded v1 section record.
typedef struct {
	int16_t sectionType;
	uint64_t groupLevel;
	uint64_t rowID;
} MADLayoutRecordSection;

FOUNDATION_EXPORT NSString * const MADLayoutRecordErrorDomain;

typedef NS_ENUM(NSInteger, MADLayoutRecordErrorCode) {
	MADLayoutRecordErrorInvalidInput = 1,
	MADLayoutRecordErrorInvalidMagic = 2,
	MADLayoutRecordErrorUnsupportedVersion = 3,
	MADLayoutRecordErrorInvalidKind = 4,
	MADLayoutRecordErrorUnsupportedFlags = 5,
	MADLayoutRecordErrorInvalidLength = 6,
	MADLayoutRecordErrorCountOverflow = 7,
	MADLayoutRecordErrorPageIdentityMismatch = 8,
	MADLayoutRecordErrorContentIdentityMismatch = 9,
	MADLayoutRecordErrorChecksumMismatch = 10,
	MADLayoutRecordErrorInvalidSectionType = 11,
	MADLayoutRecordErrorReservedFieldNonZero = 12,
	MADLayoutRecordErrorAllocationFailed = 13,

	// Derived layout store (SQLite namespace) failures.
	MADLayoutRecordErrorStoreSchema = 20,
	MADLayoutRecordErrorStoreManifest = 21,
	MADLayoutRecordErrorStoreCoverage = 22,
	MADLayoutRecordErrorStoreWrite = 23,
	MADLayoutRecordErrorStoreRead = 24,
	MADLayoutRecordErrorUnsupportedSectionClass = 25,
	MADLayoutRecordErrorNotInTransaction = 26,
};

FOUNDATION_EXPORT const uint32_t MADLayoutRecordFormatVersion;
FOUNDATION_EXPORT const NSUInteger MADLayoutRecordHeaderSize;
FOUNDATION_EXPORT const NSUInteger MADLayoutRecordRowIDSize;
FOUNDATION_EXPORT const NSUInteger MADLayoutRecordSectionSize;
FOUNDATION_EXPORT const NSUInteger MADLayoutRecordMaximumBytes;
FOUNDATION_EXPORT const uint32_t MADLayoutRecordMaximumRowIDEntries;
FOUNDATION_EXPORT const uint32_t MADLayoutRecordMaximumSectionEntries;
FOUNDATION_EXPORT const uint64_t MADLayoutRecordChecksumSeed;

/// FNV-1a 64-bit hash of bytes with the supplied seed.
FOUNDATION_EXPORT uint64_t MADLayoutRecordHashBytes(const void *bytes, NSUInteger length, uint64_t seed);
/// The 64-bit hash stored in every record header for this dependency digest.
FOUNDATION_EXPORT uint64_t MADLayoutRecordHashIdentityData(NSData *identity);
FOUNDATION_EXPORT uint64_t MADLayoutRecordHashIdentityString(NSString *identity);

/// YES when the data starts with the v1 magic; used to distinguish modern
/// records from legacy NSKeyedArchiver blobs.
FOUNDATION_EXPORT BOOL MADLayoutRecordIsModernRecord(NSData * _Nullable data);

/// Encodes a row-ID page record from exact 64-bit bit patterns.
FOUNDATION_EXPORT NSData * _Nullable MADLayoutRecordEncodeRowIDValues(const uint64_t * _Nullable values,
																	 uint32_t count,
																	 uint64_t pageIndex,
																	 uint64_t identityHash,
																	 NSError * _Nullable * _Nullable error);
/// Encodes a row-ID page record from an NSArray of integer NSNumbers.  Negative
/// signed NSNumbers are written as their two's-complement 64-bit bit pattern;
/// floating-point NSNumbers are refused rather than rounded.
FOUNDATION_EXPORT NSData * _Nullable MADLayoutRecordEncodeRowIDs(NSArray * _Nullable rowIDs,
																 uint64_t pageIndex,
																 uint64_t identityHash,
																 NSError * _Nullable * _Nullable error);

/// Encodes a section page record from raw section field values.
FOUNDATION_EXPORT NSData * _Nullable MADLayoutRecordEncodeSectionValues(const MADLayoutRecordSection * _Nullable sections,
																	   uint32_t count,
																	   uint64_t pageIndex,
																	   uint64_t identityHash,
																	   NSError * _Nullable * _Nullable error);
/// Encodes a section page record from objects answering -sectionType,
/// -groupLevel and -detailRowId (MADSectionRepresentation).
FOUNDATION_EXPORT NSData * _Nullable MADLayoutRecordEncodeSections(NSArray * _Nullable sections,
																  uint64_t pageIndex,
																  uint64_t identityHash,
																  NSError * _Nullable * _Nullable error);

/// Validates the complete record (header, lengths, identities, checksum and,
/// for section records, every field).  On success answers YES with the entry
/// count and a pointer to the payload bytes valid for the lifetime of `record`.
FOUNDATION_EXPORT BOOL MADLayoutRecordValidate(NSData * _Nullable record,
											   MADLayoutRecordKind expectedKind,
											   uint64_t expectedPageIndex,
											   uint64_t expectedIdentityHash,
											   uint32_t * _Nullable outCount,
											   const uint8_t * _Nullable * _Nullable outPayload,
											   NSError * _Nullable * _Nullable error);

/// Decodes a validated row-ID record into an NSArray of NSNumbers holding the
/// exact 64-bit bit patterns (unsigned 64-bit NSNumbers).
FOUNDATION_EXPORT NSArray<NSNumber *> * _Nullable MADLayoutRecordDecodeRowIDs(NSData * _Nullable record,
																			 uint64_t expectedPageIndex,
																			 uint64_t expectedIdentityHash,
																			 NSError * _Nullable * _Nullable error);

/// Reads one section entry from a payload previously validated by
/// MADLayoutRecordValidate.  Answers NO if index is out of range.
FOUNDATION_EXPORT BOOL MADLayoutRecordReadSectionAt(const uint8_t *payload,
													uint32_t index,
													MADLayoutRecordSection * _Nullable outSection);
/// Reads one row-ID bit pattern from a validated row-ID payload.
FOUNDATION_EXPORT BOOL MADLayoutRecordReadRowIDAt(const uint8_t *payload,
												  uint32_t index,
												  uint64_t * _Nullable outBits);

NS_ASSUME_NONNULL_END

#endif /* MAD_MADLayoutRecord_h */
