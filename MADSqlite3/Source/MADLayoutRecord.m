//
//  MADLayoutRecord.m
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import <MADSqlite3/MADLayoutRecord.h>

#import <Foundation/NSData.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSString.h>
#import <Foundation/NSError.h>
#import <Foundation/NSException.h>

#include <limits.h>
#include <stdlib.h>
#include <string.h>

NSString * const MADLayoutRecordErrorDomain = @"com.everydayapps.mad.layoutrecord";

const uint32_t MADLayoutRecordFormatVersion = 1;
const NSUInteger MADLayoutRecordHeaderSize = 40;
const NSUInteger MADLayoutRecordRowIDSize = 8;
const NSUInteger MADLayoutRecordSectionSize = 20;
const NSUInteger MADLayoutRecordMaximumBytes = (NSUInteger)64 * 1024 * 1024;
const uint32_t MADLayoutRecordMaximumRowIDEntries = (uint32_t)(((uint64_t)64 * 1024 * 1024 - 40) / 8);
const uint32_t MADLayoutRecordMaximumSectionEntries = (uint32_t)(((uint64_t)64 * 1024 * 1024 - 40) / 20);
const uint64_t MADLayoutRecordChecksumSeed = 14695981039346656037ULL;

static const uint8_t MADLayoutRecordMagic[8] = { 'M', 'A', 'D', 'P', 'G', '0', '0', '1' };
static const uint64_t MADLayoutRecordFNVPrime = 1099511628211ULL;

static NSError *MADLayoutRecordMakeError(MADLayoutRecordErrorCode code, NSString *description) {
	return [NSError errorWithDomain:MADLayoutRecordErrorDomain
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey:
		description ?: NSLocalizedString(@"The report could not be rendered.", @"Error when a derived layout record is invalid.") }];
}

static void MADLayoutRecordSetError(NSError * _Nullable * _Nullable error, MADLayoutRecordErrorCode code, NSString *description) {
	if (error != NULL) *error = MADLayoutRecordMakeError(code, description);
}

static void MADLayoutRecordPutU16(uint8_t *p, uint16_t v) {
	p[0] = (uint8_t)(v & 0xffu);
	p[1] = (uint8_t)((v >> 8) & 0xffu);
}

static void MADLayoutRecordPutU32(uint8_t *p, uint32_t v) {
	p[0] = (uint8_t)(v & 0xffu);
	p[1] = (uint8_t)((v >> 8) & 0xffu);
	p[2] = (uint8_t)((v >> 16) & 0xffu);
	p[3] = (uint8_t)((v >> 24) & 0xffu);
}

static void MADLayoutRecordPutU64(uint8_t *p, uint64_t v) {
	for (unsigned i = 0; i < 8; i++) p[i] = (uint8_t)((v >> (8u * i)) & 0xffu);
}

static uint16_t MADLayoutRecordGetU16(const uint8_t *p) {
	return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t MADLayoutRecordGetU32(const uint8_t *p) {
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t MADLayoutRecordGetU64(const uint8_t *p) {
	uint64_t v = 0;
	for (unsigned i = 0; i < 8; i++) v |= (uint64_t)p[i] << (8u * i);
	return v;
}

uint64_t MADLayoutRecordHashBytes(const void *bytes, NSUInteger length, uint64_t seed) {
	const uint8_t *p = (const uint8_t *)bytes;
	for (NSUInteger i = 0; i < length; i++) {
		seed ^= (uint64_t)p[i];
		seed *= MADLayoutRecordFNVPrime;
	}
	return seed;
}

uint64_t MADLayoutRecordHashIdentityData(NSData *identity) {
	if (identity == nil || identity.length == 0) return 0;
	return MADLayoutRecordHashBytes(identity.bytes, identity.length, MADLayoutRecordChecksumSeed);
}

uint64_t MADLayoutRecordHashIdentityString(NSString *identity) {
	if (identity.length == 0) return 0;
	NSData *utf8 = [identity dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	return MADLayoutRecordHashIdentityData(utf8);
}

BOOL MADLayoutRecordIsModernRecord(NSData *data) {
	if (![data isKindOfClass:[NSData class]] || data.length < 8) return NO;
	return memcmp(data.bytes, MADLayoutRecordMagic, 8) == 0;
}

static NSUInteger MADLayoutRecordEntrySize(MADLayoutRecordKind kind) {
	return kind == MADLayoutRecordKindSections ? MADLayoutRecordSectionSize : MADLayoutRecordRowIDSize;
}

static uint32_t MADLayoutRecordMaxEntries(MADLayoutRecordKind kind) {
	return kind == MADLayoutRecordKindSections ? MADLayoutRecordMaximumSectionEntries : MADLayoutRecordMaximumRowIDEntries;
}

static NSMutableData * _Nullable MADLayoutRecordAllocateAndBegin(uint32_t count,
														  MADLayoutRecordKind kind,
														  uint64_t pageIndex,
														  uint64_t identityHash,
														  NSUInteger *outTotal,
														  NSError * _Nullable * _Nullable error) {
	if (kind != MADLayoutRecordKindRowIDs && kind != MADLayoutRecordKindSections) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidKind, nil);
		return nil;
	}
	if (count > MADLayoutRecordMaxEntries(kind)) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorCountOverflow, nil);
		return nil;
	}
	NSUInteger entrySize = MADLayoutRecordEntrySize(kind);
	// Bounded by count <= max entries: both products cannot overflow NSUInteger on 64-bit platforms.
	uint64_t payload64 = (uint64_t)count * (uint64_t)entrySize;
	if (payload64 > (uint64_t)(MADLayoutRecordMaximumBytes - MADLayoutRecordHeaderSize)) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorCountOverflow, nil);
		return nil;
	}
	NSUInteger total = MADLayoutRecordHeaderSize + (NSUInteger)payload64;
	NSMutableData *data = [NSMutableData dataWithLength:total];
	if (data == nil) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorAllocationFailed, nil);
		return nil;
	}
	uint8_t *bytes = (uint8_t *)data.mutableBytes;
	if (bytes == NULL) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorAllocationFailed, nil);
		return nil;
	}
	memcpy(bytes, MADLayoutRecordMagic, 8);
	bytes[8] = (uint8_t)MADLayoutRecordFormatVersion;
	bytes[9] = (uint8_t)kind;
	MADLayoutRecordPutU16(bytes + 10, 0);
	MADLayoutRecordPutU32(bytes + 12, count);
	MADLayoutRecordPutU64(bytes + 16, pageIndex);
	MADLayoutRecordPutU64(bytes + 24, identityHash);
	if (outTotal != NULL) *outTotal = total;
	return data;
}

static NSData *MADLayoutRecordFinish(NSMutableData *data, NSUInteger total) {
	uint8_t *bytes = (uint8_t *)data.mutableBytes;
	uint64_t checksum = MADLayoutRecordHashBytes(bytes + 8, 24, MADLayoutRecordChecksumSeed);
	checksum = MADLayoutRecordHashBytes(bytes + MADLayoutRecordHeaderSize,
									   total - MADLayoutRecordHeaderSize, checksum);
	MADLayoutRecordPutU64(bytes + 32, checksum);
	return data;
}

NSData * _Nullable MADLayoutRecordEncodeRowIDValues(const uint64_t *values,
													uint32_t count,
													uint64_t pageIndex,
													uint64_t identityHash,
													NSError * _Nullable * _Nullable error) {
	if (count > 0 && values == NULL) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidInput, nil);
		return nil;
	}
	NSUInteger total = 0;
	NSMutableData *data = MADLayoutRecordAllocateAndBegin(count, MADLayoutRecordKindRowIDs, pageIndex, identityHash, &total, error);
	if (data == nil) return nil;
	uint8_t *payload = (uint8_t *)data.mutableBytes + MADLayoutRecordHeaderSize;
	for (uint32_t i = 0; i < count; i++) {
		MADLayoutRecordPutU64(payload + (NSUInteger)i * MADLayoutRecordRowIDSize, values[i]);
	}
	return MADLayoutRecordFinish(data, total);
}

static BOOL MADLayoutRecordRowIDBitsFromNumber(NSNumber * _Nullable number, uint64_t *outBits) {
	if (![number isKindOfClass:[NSNumber class]] || outBits == NULL) return NO;
	const char *type = number.objCType;
	if (type == NULL) return NO;
	switch (type[0]) {
		case 'c': case 's': case 'i': case 'l': case 'q': case 'B':
			*outBits = (uint64_t)(int64_t)number.longLongValue;
			return YES;
		case 'C': case 'S': case 'I': case 'L': case 'Q':
			*outBits = number.unsignedLongLongValue;
			return YES;
		default:
			// Floating-point and non-numeric NSNumbers are refused rather than rounded.
			return NO;
	}
}

NSData * _Nullable MADLayoutRecordEncodeRowIDs(NSArray *rowIDs,
											   uint64_t pageIndex,
											   uint64_t identityHash,
											   NSError * _Nullable * _Nullable error) {
	if (![rowIDs isKindOfClass:[NSArray class]]) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidInput, nil);
		return nil;
	}
	NSUInteger count = rowIDs.count;
	if (count > (NSUInteger)UINT32_MAX || count > (NSUInteger)MADLayoutRecordMaximumRowIDEntries) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorCountOverflow, nil);
		return nil;
	}
	NSUInteger total = 0;
	NSMutableData *data = MADLayoutRecordAllocateAndBegin((uint32_t)count, MADLayoutRecordKindRowIDs, pageIndex, identityHash, &total, error);
	if (data == nil) return nil;
	uint8_t *payload = (uint8_t *)data.mutableBytes + MADLayoutRecordHeaderSize;
	for (NSUInteger i = 0; i < count; i++) {
		uint64_t bits = 0;
		if (!MADLayoutRecordRowIDBitsFromNumber(rowIDs[i], &bits)) {
			MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidInput, nil);
			return nil;
		}
		MADLayoutRecordPutU64(payload + i * MADLayoutRecordRowIDSize, bits);
	}
	return MADLayoutRecordFinish(data, total);
}

NSData * _Nullable MADLayoutRecordEncodeSectionValues(const MADLayoutRecordSection *sections,
													  uint32_t count,
													  uint64_t pageIndex,
													  uint64_t identityHash,
													  NSError * _Nullable * _Nullable error) {
	if (count > 0 && sections == NULL) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidInput, nil);
		return nil;
	}
	NSUInteger total = 0;
	NSMutableData *data = MADLayoutRecordAllocateAndBegin(count, MADLayoutRecordKindSections, pageIndex, identityHash, &total, error);
	if (data == nil) return nil;
	uint8_t *payload = (uint8_t *)data.mutableBytes + MADLayoutRecordHeaderSize;
	for (uint32_t i = 0; i < count; i++) {
		MADLayoutRecordSection section = sections[i];
		if (section.sectionType < 0 || section.sectionType > 7) {
			MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidSectionType, nil);
			return nil;
		}
		uint8_t *rec = payload + (NSUInteger)i * MADLayoutRecordSectionSize;
		MADLayoutRecordPutU16(rec + 0, (uint16_t)section.sectionType);
		MADLayoutRecordPutU16(rec + 2, 0);
		MADLayoutRecordPutU64(rec + 4, section.groupLevel);
		MADLayoutRecordPutU64(rec + 12, section.rowID);
	}
	return MADLayoutRecordFinish(data, total);
}

NSData * _Nullable MADLayoutRecordEncodeSections(NSArray *sections,
												 uint64_t pageIndex,
												 uint64_t identityHash,
												 NSError * _Nullable * _Nullable error) {
	if (![sections isKindOfClass:[NSArray class]]) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidInput, nil);
		return nil;
	}
	NSUInteger count = sections.count;
	if (count > (NSUInteger)UINT32_MAX || count > (NSUInteger)MADLayoutRecordMaximumSectionEntries) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorCountOverflow, nil);
		return nil;
	}
	SEL selType = NSSelectorFromString(@"sectionType");
	SEL selGroup = NSSelectorFromString(@"groupLevel");
	SEL selRow = NSSelectorFromString(@"detailRowId");
	typedef int16_t (*MADLayoutTypeIMP)(id, SEL);
	typedef NSUInteger (*MADLayoutUnsignedIMP)(id, SEL);
	NSUInteger total = 0;
	NSMutableData *data = MADLayoutRecordAllocateAndBegin((uint32_t)count, MADLayoutRecordKindSections, pageIndex, identityHash, &total, error);
	if (data == nil) return nil;
	uint8_t *payload = (uint8_t *)data.mutableBytes + MADLayoutRecordHeaderSize;
	for (NSUInteger i = 0; i < count; i++) {
		id item = sections[i];
		if (![item respondsToSelector:selType] || ![item respondsToSelector:selGroup] || ![item respondsToSelector:selRow]) {
			MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidInput, nil);
			return nil;
		}
		MADLayoutTypeIMP typeIMP = (MADLayoutTypeIMP)[item methodForSelector:selType];
		MADLayoutUnsignedIMP groupIMP = (MADLayoutUnsignedIMP)[item methodForSelector:selGroup];
		MADLayoutUnsignedIMP rowIMP = (MADLayoutUnsignedIMP)[item methodForSelector:selRow];
		if (typeIMP == NULL || groupIMP == NULL || rowIMP == NULL) {
			MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidInput, nil);
			return nil;
		}
		int16_t sectionType = typeIMP(item, selType);
		if (sectionType < 0 || sectionType > 7) {
			MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidSectionType, nil);
			return nil;
		}
		uint64_t groupLevel = (uint64_t)groupIMP(item, selGroup);
		uint64_t rowID = (uint64_t)rowIMP(item, selRow);
		uint8_t *rec = payload + i * MADLayoutRecordSectionSize;
		MADLayoutRecordPutU16(rec + 0, (uint16_t)sectionType);
		MADLayoutRecordPutU16(rec + 2, 0);
		MADLayoutRecordPutU64(rec + 4, groupLevel);
		MADLayoutRecordPutU64(rec + 12, rowID);
	}
	return MADLayoutRecordFinish(data, total);
}

BOOL MADLayoutRecordValidate(NSData *record,
							 MADLayoutRecordKind expectedKind,
							 uint64_t expectedPageIndex,
							 uint64_t expectedIdentityHash,
							 uint32_t *outCount,
							 const uint8_t **outPayload,
							 NSError **error) {
	if (outCount != NULL) *outCount = 0;
	if (outPayload != NULL) *outPayload = NULL;
	if (expectedKind != MADLayoutRecordKindRowIDs && expectedKind != MADLayoutRecordKindSections) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidKind, nil);
		return NO;
	}
	if (![record isKindOfClass:[NSData class]]) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidLength, nil);
		return NO;
	}
	NSUInteger length = record.length;
	const uint8_t *bytes = (const uint8_t *)record.bytes;
	if (bytes == NULL || length < MADLayoutRecordHeaderSize || length > MADLayoutRecordMaximumBytes) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidLength, nil);
		return NO;
	}
	if (memcmp(bytes, MADLayoutRecordMagic, 8) != 0) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidMagic, nil);
		return NO;
	}
	if (bytes[8] != (uint8_t)MADLayoutRecordFormatVersion) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorUnsupportedVersion, nil);
		return NO;
	}
	if (bytes[9] != (uint8_t)expectedKind) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidKind, nil);
		return NO;
	}
	if (MADLayoutRecordGetU16(bytes + 10) != 0) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorUnsupportedFlags, nil);
		return NO;
	}
	uint32_t count = MADLayoutRecordGetU32(bytes + 12);
	if (count > MADLayoutRecordMaxEntries(expectedKind)) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorCountOverflow, nil);
		return NO;
	}
	NSUInteger entrySize = MADLayoutRecordEntrySize(expectedKind);
	uint64_t payload64 = (uint64_t)count * (uint64_t)entrySize;
	if (payload64 != (uint64_t)(length - MADLayoutRecordHeaderSize)) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidLength, nil);
		return NO;
	}
	if (MADLayoutRecordGetU64(bytes + 16) != expectedPageIndex) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorPageIdentityMismatch, nil);
		return NO;
	}
	if (MADLayoutRecordGetU64(bytes + 24) != expectedIdentityHash) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorContentIdentityMismatch, nil);
		return NO;
	}
	const uint8_t *payload = bytes + MADLayoutRecordHeaderSize;
	uint64_t checksum = MADLayoutRecordHashBytes(bytes + 8, 24, MADLayoutRecordChecksumSeed);
	checksum = MADLayoutRecordHashBytes(payload, (NSUInteger)payload64, checksum);
	if (checksum != MADLayoutRecordGetU64(bytes + 32)) {
		MADLayoutRecordSetError(error, MADLayoutRecordErrorChecksumMismatch, nil);
		return NO;
	}
	if (expectedKind == MADLayoutRecordKindSections) {
		for (uint32_t i = 0; i < count; i++) {
			const uint8_t *rec = payload + (NSUInteger)i * MADLayoutRecordSectionSize;
			int16_t sectionType = (int16_t)MADLayoutRecordGetU16(rec + 0);
			if (sectionType < 0 || sectionType > 7) {
				MADLayoutRecordSetError(error, MADLayoutRecordErrorInvalidSectionType, nil);
				return NO;
			}
			if (MADLayoutRecordGetU16(rec + 2) != 0) {
				MADLayoutRecordSetError(error, MADLayoutRecordErrorReservedFieldNonZero, nil);
				return NO;
			}
		}
	}
	if (outCount != NULL) *outCount = count;
	if (outPayload != NULL) *outPayload = payload;
	return YES;
}

NSArray<NSNumber *> * _Nullable MADLayoutRecordDecodeRowIDs(NSData *record,
															uint64_t expectedPageIndex,
															uint64_t expectedIdentityHash,
															NSError * _Nullable * _Nullable error) {
	uint32_t count = 0;
	const uint8_t *payload = NULL;
	if (!MADLayoutRecordValidate(record, MADLayoutRecordKindRowIDs, expectedPageIndex, expectedIdentityHash,
								 &count, &payload, error)) {
		return nil;
	}
	NSMutableArray<NSNumber *> *result = [NSMutableArray arrayWithCapacity:count];
	for (uint32_t i = 0; i < count; i++) {
		uint64_t bits = MADLayoutRecordGetU64(payload + (NSUInteger)i * MADLayoutRecordRowIDSize);
		[result addObject:[NSNumber numberWithUnsignedLongLong:bits]];
	}
	return result;
}

BOOL MADLayoutRecordReadSectionAt(const uint8_t *payload, uint32_t index, MADLayoutRecordSection *outSection) {
	if (payload == NULL) return NO;
	const uint8_t *rec = payload + (NSUInteger)index * MADLayoutRecordSectionSize;
	if (outSection != NULL) {
		outSection->sectionType = (int16_t)MADLayoutRecordGetU16(rec + 0);
		outSection->groupLevel = MADLayoutRecordGetU64(rec + 4);
		outSection->rowID = MADLayoutRecordGetU64(rec + 12);
	}
	return YES;
}

BOOL MADLayoutRecordReadRowIDAt(const uint8_t *payload, uint32_t index, uint64_t *outBits) {
	if (payload == NULL) return NO;
	if (outBits != NULL) *outBits = MADLayoutRecordGetU64(payload + (NSUInteger)index * MADLayoutRecordRowIDSize);
	return YES;
}
