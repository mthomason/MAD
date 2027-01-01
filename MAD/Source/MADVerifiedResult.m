//
//  MADVerifiedResult.m
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Engine-owned verified result handle, connection factory and lease lifetime
//  (R1.0D2B).  See MADVerifiedResult.h and
//  docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md §3.3–§3.6.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADVerifiedResult.h"
#import "MADReceiptV3Internal.h"

#import <MAD/MADPublication.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportExportSource.h>

#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADStreamingSHA256.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTable.h>

#import <MADSqlite3/MADVerifiedRowAccess.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <sqlite3.h>

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#include <wchar.h>
#else
#include <unistd.h>
#endif

NSString * const MADVerifiedResultErrorDomain = @"com.everydayapps.mad.verifiedresult";
NSString * const MADVerifiedResultFailureCategoryErrorKey = @"MADVerifiedResultFailureCategory";
NSString * const MADVerifiedResultReasonErrorKey = @"MADVerifiedResultReason";
NSString * const MADVerifiedResultEntryGenerationErrorKey = @"MADVerifiedResultEntryGeneration";
NSString * const MADVerifiedResultVerificationStateErrorKey = @"MADVerifiedResultVerificationState";
NSString * const MADVerifiedLayoutVerificationClassContentVerified = @"content-verified";
NSString * const MADVerifiedLayoutVerificationClassUnbound = @"unbound";

// The retained column map is parsed into memory; refuse an implausibly large
// map rather than allocating it from an untrusted receipt length.
static const uint64_t MADVerifiedMaximumColumnMapBytes = 64ULL * 1024 * 1024;
// Bound the receipt bytes read from generation.json.
static const uint64_t MADVerifiedMaximumReceiptBytes = 16ULL * 1024 * 1024;
// Bound total retained verified map bytes per handle.
static const uint64_t MADVerifiedMaximumRetainedMapBytes = 256ULL * 1024 * 1024;
// Bounded copy/hash chunk.
static const size_t MADVerifiedIODefaultChunkBytes = 1024 * 1024;

#pragma mark - Test interlock and bounded test limits

static NSLock *MADVerifiedTestCoordinationLock(void) {
	static NSLock *lock = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		lock = [[NSLock alloc] init];
	});
	return lock;
}

static void (^gMADVerifiedTestInterlock)(NSString *stage);
static int gMADVerifiedTestInterlockInstalled;
static uint64_t gMADVerifiedTestMaximumColumnMapBytes;
static uint64_t gMADVerifiedTestMaximumRetainedMapBytes;
static BOOL gMADVerifiedTestSnapshotCloseFailure;
static BOOL gMADVerifiedTestMapReadFailure;

static uint64_t MADVerifiedMaximumColumnMapBytesValue(void) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	uint64_t value = gMADVerifiedTestMaximumColumnMapBytes;
	[lock unlock];
	return value > 0 ? value : MADVerifiedMaximumColumnMapBytes;
}

static uint64_t MADVerifiedMaximumRetainedMapBytesValue(void) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	uint64_t value = gMADVerifiedTestMaximumRetainedMapBytes;
	[lock unlock];
	return value > 0 ? value : MADVerifiedMaximumRetainedMapBytes;
}

void MADVerifiedResultSetTestInterlock(void (^block)(NSString *stage)) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	gMADVerifiedTestInterlock = [block copy];
	__atomic_store_n(&gMADVerifiedTestInterlockInstalled, block != nil ? 1 : 0, __ATOMIC_RELEASE);
	[lock unlock];
}

void MADVerifiedResultSetTestMapLimits(uint64_t maximumColumnMapBytes,
									   uint64_t maximumRetainedMapBytes) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	gMADVerifiedTestMaximumColumnMapBytes = maximumColumnMapBytes;
	gMADVerifiedTestMaximumRetainedMapBytes = maximumRetainedMapBytes;
	[lock unlock];
}

void MADVerifiedResultSetTestSnapshotCloseFailure(BOOL failNextClose) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	gMADVerifiedTestSnapshotCloseFailure = failNextClose;
	[lock unlock];
}

static BOOL MADVerifiedConsumeTestSnapshotCloseFailure(void) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	BOOL value = gMADVerifiedTestSnapshotCloseFailure;
	gMADVerifiedTestSnapshotCloseFailure = NO;
	[lock unlock];
	return value;
}

void MADVerifiedResultSetTestMapReadFailure(BOOL failNextRead) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	gMADVerifiedTestMapReadFailure = failNextRead;
	[lock unlock];
}

static BOOL MADVerifiedConsumeTestMapReadFailure(void) {
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	BOOL value = gMADVerifiedTestMapReadFailure;
	gMADVerifiedTestMapReadFailure = NO;
	[lock unlock];
	return value;
}

static void MADVerifiedRunInterlock(NSString *stage) {
	if (__atomic_load_n(&gMADVerifiedTestInterlockInstalled, __ATOMIC_ACQUIRE) == 0) return;
	NSLock *lock = MADVerifiedTestCoordinationLock();
	[lock lock];
	void (^block)(NSString *) = [gMADVerifiedTestInterlock copy];
	[lock unlock];
	if (block != NULL) block(stage);
}

#pragma mark - Per-operation work accounting

/// Thread-local completed verification/copy accumulator for one observation call.
/// Concurrent operations run on separate threads and therefore never contribute
/// to each other's per-call fields; handle-wide cumulative counters remain
/// separate and are captured under the handle lock at completion.
@interface MADVerifiedWorkAccount : NSObject {
@public
	uint64_t mapBytes;
	uint64_t rowBytes;
	uint64_t copyBytes;
}
@end

@implementation MADVerifiedWorkAccount
@end

static NSString * const MADVerifiedWorkAccountStackKey = @"MADVerifiedWorkAccountStack";

static void MADVerifiedPushWorkAccount(MADVerifiedWorkAccount *account) {
	if (account == nil) return;
	NSMutableDictionary *dictionary = [NSThread currentThread].threadDictionary;
	NSMutableArray *stack = dictionary[MADVerifiedWorkAccountStackKey];
	if (![stack isKindOfClass:[NSMutableArray class]]) {
		stack = [[NSMutableArray alloc] init];
		dictionary[MADVerifiedWorkAccountStackKey] = stack;
	}
	[stack addObject:account];
}

static void MADVerifiedPopWorkAccount(void) {
	NSMutableDictionary *dictionary = [NSThread currentThread].threadDictionary;
	NSMutableArray *stack = dictionary[MADVerifiedWorkAccountStackKey];
	if ([stack isKindOfClass:[NSMutableArray class]] && stack.count > 0) [stack removeLastObject];
}

static MADVerifiedWorkAccount *MADVerifiedCurrentWorkAccount(void) {
	NSMutableDictionary *dictionary = [NSThread currentThread].threadDictionary;
	NSMutableArray *stack = dictionary[MADVerifiedWorkAccountStackKey];
	return [stack isKindOfClass:[NSMutableArray class]] ? stack.lastObject : nil;
}

static void MADVerifiedRecordVerifiedMapBytes(uint64_t bytes) {
	MADVerifiedWorkAccount *account = MADVerifiedCurrentWorkAccount();
	if (account != nil) account->mapBytes += bytes;
}

static void MADVerifiedRecordVerifiedRowBytes(uint64_t bytes) {
	MADVerifiedWorkAccount *account = MADVerifiedCurrentWorkAccount();
	if (account != nil) account->rowBytes += bytes;
}

static void MADVerifiedRecordCopiedSnapshotBytes(uint64_t bytes) {
	MADVerifiedWorkAccount *account = MADVerifiedCurrentWorkAccount();
	if (account != nil) account->copyBytes += bytes;
}

#pragma mark - Errors

static NSError *MADVerifiedError(NSInteger code,
								 NSString * _Nullable categoryToken,
								 NSString * _Nullable reasonToken,
								 NSString *message,
								 NSString * _Nullable generation,
								 NSError * _Nullable underlying) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message ?: @"The verified result is unavailable.";
	info[NSLocalizedFailureReasonErrorKey] = message ?: @"";
	if (categoryToken.length > 0) info[MADVerifiedResultFailureCategoryErrorKey] = categoryToken;
	if (reasonToken.length > 0) info[MADVerifiedResultReasonErrorKey] = reasonToken;
	if (generation.length > 0) info[MADVerifiedResultEntryGenerationErrorKey] = generation;
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADVerifiedResultErrorDomain code:code userInfo:info];
}

static NSError *MADVerifiedErrorForStorage(NSError *storageError, NSString *reason, NSString *message) {
	if (storageError == nil) return MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", reason, message, nil, nil);
	if ([storageError.domain isEqualToString:MADPrivateStorageErrorDomain]) {
		if (storageError.code == MADPrivateStorageErrorDatabaseInUse) {
			return MADVerifiedError(MADVerifiedResultErrorDatabaseInUse, nil, reason, message, nil, storageError);
		}
		if (storageError.code == MADPrivateStorageErrorIO) {
			return MADVerifiedError(MADVerifiedResultErrorIO, nil, reason, message, nil, storageError);
		}
		if (storageError.code == MADPrivateStorageErrorInsecurePermissions ||
			storageError.code == MADPrivateStorageErrorOwnershipMismatch ||
			storageError.code == MADPrivateStorageErrorUnsupportedLocation) {
			return MADVerifiedError(MADVerifiedResultErrorPermission, @"context_incompatible", reason, message, nil, storageError);
		}
	}
	return MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", reason, message, nil, storageError);
}

static BOOL MADVerifiedErrorIsCancellation(NSError *error) {
	if (error == nil) return NO;
	if ([error.domain isEqualToString:MADVerifiedResultErrorDomain] &&
		error.code == MADVerifiedResultErrorCancelled) return YES;
	if ([error.domain isEqualToString:MADStreamingSHA256ErrorDomain] &&
		error.code == MADStreamingSHA256ErrorCancelled) return YES;
	id reason = error.userInfo[MADVerifiedResultReasonErrorKey];
	return [reason isKindOfClass:[NSString class]] && [(NSString *)reason isEqualToString:@"cancelled"];
}

static NSError *MADVerifiedCancelledError(void);

/// YES when the error represents transient contention, a permission/context
/// refusal, an I/O failure or a resource/storage failure rather than confirmed
/// corruption or damage.  Such failures must never be classified as damage.
static BOOL MADVerifiedErrorHasResourceCause(NSError *error) {
	if (error == nil) return NO;
	if ([error.domain isEqualToString:MADVerifiedResultErrorDomain]) {
		if (error.code == MADVerifiedResultErrorIO ||
			error.code == MADVerifiedResultErrorDatabaseInUse ||
			error.code == MADVerifiedResultErrorPermission ||
			error.code == MADVerifiedResultErrorAdapterUnavailable ||
			error.code == MADVerifiedResultErrorContextIncompatible) {
			return YES;
		}
		NSString *reason = error.userInfo[MADVerifiedResultReasonErrorKey];
		if ([reason isKindOfClass:[NSString class]]) {
			if ([reason isEqualToString:@"snapshot_directory_failed"] ||
				[reason isEqualToString:@"snapshot_create_failed"] ||
				[reason isEqualToString:@"snapshot_close_failed"] ||
				[reason isEqualToString:@"snapshot_open_failed"] ||
				[reason isEqualToString:@"snapshot_hash_failed"] ||
				[reason isEqualToString:@"row_file_claim_failed"] ||
				[reason isEqualToString:@"descriptor_duplicate_failed"] ||
				[reason isEqualToString:@"admission_alloc_failed"] ||
				[reason isEqualToString:@"row_file_hash_failed"] ||
				[reason isEqualToString:@"column_map_read_failed"] ||
				[reason isEqualToString:@"column_map_hash_failed"]) {
				return YES;
			}
		}
		NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
		if ([underlying isKindOfClass:[NSError class]]) return MADVerifiedErrorHasResourceCause(underlying);
		return NO;
	}
	if ([error.domain isEqualToString:MADPrivateStorageErrorDomain]) {
		return error.code == MADPrivateStorageErrorIO || error.code == MADPrivateStorageErrorDatabaseInUse;
	}
	if ([error.domain isEqualToString:MADStreamingSHA256ErrorDomain]) {
		return error.code == MADStreamingSHA256ErrorReadFailed ||
			error.code == MADStreamingSHA256ErrorProcessingFailed ||
			error.code == MADStreamingSHA256ErrorBackendUnavailable;
	}
	return NO;
}

typedef NS_ENUM(NSInteger, MADVerifiedFailureClass) {
	MADVerifiedFailureClassNone = 0,
	MADVerifiedFailureClassConfirmedDamage,
	MADVerifiedFailureClassCancelled,
	MADVerifiedFailureClassUnavailable,
	MADVerifiedFailureClassInvalidated,
};

/// Unwraps a verified SQLite connect failure to the admission/validation error
/// that refused it, preserving its stable code/category/reason.
static NSError *MADVerifiedEffectiveError(NSError *rawError) {
	if (rawError == nil) return nil;
	NSError *underlying = rawError.userInfo[NSUnderlyingErrorKey];
	if ([rawError.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
		rawError.code == MADDatabaseSqlite3ErrorConnectFailed &&
		[underlying isKindOfClass:[NSError class]] &&
		([underlying.domain isEqualToString:MADVerifiedResultErrorDomain] ||
		 [underlying.domain isEqualToString:MADPrivateStorageErrorDomain])) {
		return underlying;
	}
	return rawError;
}

static NSError *MADVerifiedResourceError(NSError *effective, NSString *reason, NSString *generation) {
	NSString *token = reason.length > 0 ? reason : @"storage_resource_failed";
	NSString *message = effective.localizedDescription ?: @"The verified result could not be read because of an I/O or resource failure.";
	return MADVerifiedError(MADVerifiedResultErrorIO, nil, token, message, generation, effective);
}

/// Classifies a raw verification, binding or structural-observation failure
/// into confirmed damage, cancellation, unavailable (resource/context) or
/// stale selection, returning a stable-domain error with preserved causes.
static MADVerifiedFailureClass MADVerifiedClassifyFailure(NSError *rawError,
														  MADDataTableStructuralObservation *tableObservation,
														  NSString *generation,
														  NSError **outClassified) {
	if (outClassified != NULL) *outClassified = nil;
	if (rawError == nil && tableObservation == nil) return MADVerifiedFailureClassNone;
	NSError *effective = MADVerifiedEffectiveError(rawError ?: tableObservation.failureError);
	if (MADVerifiedErrorIsCancellation(rawError) || MADVerifiedErrorIsCancellation(effective) ||
		MADVerifiedErrorIsCancellation(tableObservation.failureError)) {
		NSError *cancelled = MADVerifiedCancelledError();
		if (outClassified != NULL) *outClassified = cancelled;
		return MADVerifiedFailureClassCancelled;
	}
	NSString *effectiveReason = effective.userInfo[MADVerifiedResultReasonErrorKey];
	if ([effective.domain isEqualToString:MADVerifiedResultErrorDomain]) {
		NSString *category = effective.userInfo[MADVerifiedResultFailureCategoryErrorKey];
		if (effective.code == MADVerifiedResultErrorInvalidated ||
			effective.code == MADVerifiedResultErrorPublicationChanged) {
			if (outClassified != NULL) *outClassified = effective;
			return MADVerifiedFailureClassInvalidated;
		}
		if ([category isEqualToString:@"content_digest_mismatch"] ||
			[category isEqualToString:@"structural_damage"] ||
			[category isEqualToString:@"inconsistent_metadata"]) {
			if (MADVerifiedErrorHasResourceCause(effective)) {
				if (outClassified != NULL) *outClassified = MADVerifiedResourceError(effective, effectiveReason, generation);
				return MADVerifiedFailureClassUnavailable;
			}
			if (outClassified != NULL) *outClassified = effective;
			return MADVerifiedFailureClassConfirmedDamage;
		}
		if (effective.code == MADVerifiedResultErrorIO ||
			effective.code == MADVerifiedResultErrorDatabaseInUse ||
			effective.code == MADVerifiedResultErrorPermission ||
			effective.code == MADVerifiedResultErrorAdapterUnavailable ||
			effective.code == MADVerifiedResultErrorContextIncompatible ||
			[category isEqualToString:@"context_incompatible"] ||
			[category isEqualToString:@"definition_incompatible"] ||
			[category isEqualToString:@"unverified_historical"]) {
			if ([category isEqualToString:@"structural_damage"] || MADVerifiedErrorHasResourceCause(effective)) {
				if (outClassified != NULL) *outClassified = [category isEqualToString:@"structural_damage"]
					? MADVerifiedResourceError(effective, effectiveReason, generation)
					: effective;
			} else if (outClassified != NULL) {
				*outClassified = effective;
			}
			return MADVerifiedFailureClassUnavailable;
		}
		if (effective.code == MADVerifiedResultErrorUnsupportedPublication ||
			[category isEqualToString:@"unsupported_publication"]) {
			if (outClassified != NULL) *outClassified = effective;
			return MADVerifiedFailureClassUnavailable;
		}
		if (MADVerifiedErrorHasResourceCause(effective)) {
			if (outClassified != NULL) *outClassified = effective;
			return MADVerifiedFailureClassUnavailable;
		}
		if (outClassified != NULL) *outClassified = effective;
		return MADVerifiedFailureClassUnavailable;
	}
	if ([effective.domain isEqualToString:MADPrivateStorageErrorDomain]) {
		if (effective.code == MADPrivateStorageErrorDatabaseInUse ||
			effective.code == MADPrivateStorageErrorIO ||
			effective.code == MADPrivateStorageErrorInsecurePermissions ||
			effective.code == MADPrivateStorageErrorOwnershipMismatch ||
			effective.code == MADPrivateStorageErrorUnsupportedLocation) {
			if (outClassified != NULL) *outClassified = effective;
			return MADVerifiedFailureClassUnavailable;
		}
		NSError *mapped = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"storage_path_refused",
			effective.localizedDescription ?: @"The verified result storage path was refused.", generation, effective);
		if (outClassified != NULL) *outClassified = mapped;
		return MADVerifiedFailureClassConfirmedDamage;
	}
	NSString *tableReason = tableObservation.failureReason;
	if (tableReason.length > 0) {
		NSError *underlying = tableObservation.failureError ?: rawError;
		if ([tableReason isEqualToString:@"row_count_mismatch"]) {
			if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"row_count_mismatch",
				@"The observed SQLite row count disagrees with the recorded row count.", generation, underlying);
			return MADVerifiedFailureClassConfirmedDamage;
		}
		if ([tableReason isEqualToString:@"row_schema_mismatch"]) {
			if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"row_schema_mismatch",
				@"The SQLite table structure disagrees with the retained column map.", generation, underlying);
			return MADVerifiedFailureClassConfirmedDamage;
		}
		if ([tableReason isEqualToString:@"database_file_integrity_failed"] ||
			[tableReason isEqualToString:@"row_database_integrity_failed"] ||
			[tableReason isEqualToString:@"row_count_query_failed"] ||
			[tableReason isEqualToString:@"row_schema_unreadable"] ||
			[tableReason isEqualToString:@"column_map_unreadable"] ||
			[tableReason isEqualToString:@"column_map_structure_invalid"] ||
			[tableReason isEqualToString:@"column_map_malformed"]) {
			NSInteger primary = (NSInteger)(tableObservation.failureSQLiteCode & 0xFF);
			BOOL resourceCode = (primary == SQLITE_NOMEM || primary == SQLITE_FULL || primary == SQLITE_IOERR ||
				primary == SQLITE_BUSY || primary == SQLITE_LOCKED || primary == SQLITE_CANTOPEN ||
				primary == SQLITE_READONLY || primary == SQLITE_PERM || primary == SQLITE_AUTH ||
				primary == SQLITE_PROTOCOL || primary == SQLITE_TOOBIG);
			if (resourceCode) {
				if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"row_observation_io_failed",
					@"The verified row database structure could not be observed because of an I/O or resource failure.", generation, underlying);
				return MADVerifiedFailureClassUnavailable;
			}
			if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", tableReason,
				@"The verified row database structure disagrees with the retained column map or is damaged.", generation, underlying);
			return MADVerifiedFailureClassConfirmedDamage;
		}
		if ([tableReason isEqualToString:@"verified_table_binding_refused"]) {
			if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"table_binding_mismatch",
				@"The verified table binding does not match the entry and retained map.", generation, underlying);
			return MADVerifiedFailureClassInvalidated;
		}
		if ([tableReason isEqualToString:@"connection_open_failed"] ||
			[tableReason isEqualToString:@"verified_table_load_failed"]) {
			if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"row_observation_io_failed",
				@"The verified row database could not be opened for structural observation.", generation, underlying);
			return MADVerifiedFailureClassUnavailable;
		}
	}
	if ([effective.domain isEqualToString:MADDatabaseSqlite3ErrorDomain]) {
		NSString *reason = nil;
		if (effective.code == MADDatabaseSqlite3ErrorRowCountMismatch) reason = @"row_count_mismatch";
		else if (effective.code == MADDatabaseSqlite3ErrorRowSchemaMismatch) reason = @"row_schema_mismatch";
		else if (effective.code == MADDatabaseSqlite3ErrorRowDatabaseInvalid) reason = @"database_file_integrity_failed";
		if (reason.length > 0) {
			if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", reason,
				effective.localizedDescription ?: @"The verified row database structure is damaged or inconsistent.", generation, effective);
			return MADVerifiedFailureClassConfirmedDamage;
		}
	}
	if (outClassified != NULL) *outClassified = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"row_observation_io_failed",
		effective.localizedDescription ?: @"The verified result operation failed for an I/O or resource reason.", generation, effective);
	return MADVerifiedFailureClassUnavailable;
}

#pragma mark - File safety and identity

typedef struct {
	uint64_t size;
#if defined(_WIN32)
	uint64_t volumeSerial;
	uint64_t fileIndex;
	uint64_t lastWriteTime;
	uint64_t changeTime;
#else
	uint64_t dev;
	uint64_t ino;
	int64_t mtimeSec;
	int64_t mtimeNsec;
	int64_t ctimeSec;
	int64_t ctimeNsec;
#endif
	BOOL valid;
} MADVerifiedFileIdentity;

static BOOL MADVerifiedFileIdentityEqual(const MADVerifiedFileIdentity *a, const MADVerifiedFileIdentity *b) {
	if (!a->valid || !b->valid) return NO;
	if (a->size != b->size) return NO;
#if defined(_WIN32)
	return a->volumeSerial == b->volumeSerial && a->fileIndex == b->fileIndex &&
		a->lastWriteTime == b->lastWriteTime && a->changeTime == b->changeTime;
#else
	// ctime changes when the original pathname link is removed/replaced even
	// though the verified inode's bytes are unchanged; pathname replacement must
	// not invalidate descriptor-bound consumption of verified A.  mtime/size/inode
	// identity catches ordinary in-place writes; fresh verification catches byte
	// changes even when metadata is preserved.
	return a->dev == b->dev && a->ino == b->ino &&
		a->mtimeSec == b->mtimeSec && a->mtimeNsec == b->mtimeNsec;
#endif
}

static MADVerifiedFileIdentity MADVerifiedIdentityFromStat(const struct stat *st) {
	MADVerifiedFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
	identity.valid = YES;
	identity.size = (uint64_t)st->st_size;
#if !defined(_WIN32)
	identity.dev = (uint64_t)st->st_dev;
	identity.ino = (uint64_t)st->st_ino;
#if defined(__APPLE__)
	identity.mtimeSec = (int64_t)st->st_mtimespec.tv_sec;
	identity.mtimeNsec = (int64_t)st->st_mtimespec.tv_nsec;
	identity.ctimeSec = (int64_t)st->st_ctimespec.tv_sec;
	identity.ctimeNsec = (int64_t)st->st_ctimespec.tv_nsec;
#else
	identity.mtimeSec = (int64_t)st->st_mtim.tv_sec;
	identity.mtimeNsec = (int64_t)st->st_mtim.tv_nsec;
	identity.ctimeSec = (int64_t)st->st_ctim.tv_sec;
	identity.ctimeNsec = (int64_t)st->st_ctim.tv_nsec;
#endif
#endif
	return identity;
}

#if defined(_WIN32)
static wchar_t *MADVerifiedWidePath(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int needed = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (needed <= 0) return NULL;
	wchar_t *wide = (wchar_t *)calloc((size_t)needed, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, needed) <= 0) {
		free(wide);
		return NULL;
	}
	return wide;
}
#endif

static MADVerifiedFileIdentity MADVerifiedIdentityFromFD(int fd) {
	MADVerifiedFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
#if defined(_WIN32)
	struct _stat64 st;
	if (_fstat64(fd, &st) == 0) {
		identity.size = (uint64_t)st.st_size;
		HANDLE handle = (HANDLE)_get_osfhandle(fd);
		if (handle != INVALID_HANDLE_VALUE) {
			BY_HANDLE_FILE_INFORMATION info;
			if (GetFileInformationByHandle(handle, &info)) {
				identity.volumeSerial = info.dwVolumeSerialNumber;
				identity.fileIndex = ((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow;
				identity.lastWriteTime = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | (uint64_t)info.ftLastWriteTime.dwLowDateTime;
				identity.changeTime = ((uint64_t)info.ftCreationTime.dwHighDateTime << 32) | (uint64_t)info.ftCreationTime.dwLowDateTime;
				identity.valid = YES;
			}
		}
	}
#else
	struct stat st;
	if (fstat(fd, &st) == 0) {
		identity = MADVerifiedIdentityFromStat(&st);
		identity.valid = S_ISREG(st.st_mode);
	}
#endif
	return identity;
}

static MADVerifiedFileIdentity MADVerifiedIdentityFromPath(NSString *path) {
	MADVerifiedFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
#if defined(_WIN32)
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return identity;
	HANDLE handle = CreateFileW(wide, FILE_READ_ATTRIBUTES,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return identity;
	BY_HANDLE_FILE_INFORMATION info;
	if (GetFileInformationByHandle(handle, &info)) {
		identity.size = ((uint64_t)info.nFileSizeHigh << 32) | (uint64_t)info.nFileSizeLow;
		identity.volumeSerial = info.dwVolumeSerialNumber;
		identity.fileIndex = ((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow;
		identity.lastWriteTime = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | (uint64_t)info.ftLastWriteTime.dwLowDateTime;
		identity.changeTime = ((uint64_t)info.ftCreationTime.dwHighDateTime << 32) | (uint64_t)info.ftCreationTime.dwLowDateTime;
		identity.valid = YES;
	}
	CloseHandle(handle);
#else
	struct stat st;
	if (stat(path.fileSystemRepresentation, &st) == 0) {
		identity = MADVerifiedIdentityFromStat(&st);
		identity.valid = S_ISREG(st.st_mode);
	}
#endif
	return identity;
}

static int MADVerifiedRawOpenReadOnly(NSString *path) {
#if defined(_WIN32)
	// Deny write and delete sharing for the lifetime of this descriptor.  The
	// verified snapshot is later opened by SQLite through its path on Windows;
	// holding this read-only handle with FILE_SHARE_READ keeps the exact object
	// accepted above unmodifiable and undeletable until cleanup closes it.
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return -1;
	HANDLE handle = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL,
								OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return -1;
	int fd = _open_osfhandle((intptr_t)handle, _O_RDONLY | _O_BINARY | _O_NOINHERIT);
	if (fd < 0) {
		CloseHandle(handle);
		return -1;
	}
	return fd;
#else
	return open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
#endif
}

static int MADVerifiedRawOpenWriteOnly(NSString *path) {
#if defined(_WIN32)
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return -1;
	int fd = _wopen(wide, _O_WRONLY | _O_BINARY | _O_NOINHERIT);
	free(wide);
	return fd;
#else
	return open(path.fileSystemRepresentation, O_WRONLY | O_CLOEXEC | O_NOFOLLOW);
#endif
}

static void MADVerifiedCloseFD(int *fd) {
	if (fd == NULL || *fd < 0) return;
	int descriptor = *fd;
	*fd = -1;
#if defined(_WIN32)
	_close(descriptor);
#else
	close(descriptor);
#endif
}

static int MADVerifiedDuplicateDescriptor(int fd) {
#if defined(_WIN32)
	(void)fd;
	return -1;
#else
	int duplicate = -1;
#if defined(F_DUPFD_CLOEXEC)
	duplicate = fcntl(fd, F_DUPFD_CLOEXEC, 0);
#endif
	if (duplicate < 0) {
		duplicate = dup(fd);
		if (duplicate >= 0) (void)fcntl(duplicate, F_SETFD, FD_CLOEXEC);
	}
	return duplicate;
#endif
}

static long long MADVerifiedRawRead(int fd, void *buffer, size_t length) {
#if defined(_WIN32)
	int result = _read(fd, buffer, (unsigned int)length);
	return (long long)result;
#else
	ssize_t result;
	do {
		result = read(fd, buffer, length);
	} while (result < 0 && errno == EINTR);
	return (long long)result;
#endif
}

static BOOL MADVerifiedRawWriteAll(int fd, const void *bytes, size_t length, NSError **error) {
	const uint8_t *cursor = (const uint8_t *)bytes;
	size_t remaining = length;
	while (remaining > 0) {
#if defined(_WIN32)
		int written = _write(fd, cursor, (unsigned int)(remaining > INT_MAX ? INT_MAX : remaining));
		if (written <= 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_write_failed",
				@"The verified snapshot could not be written.", nil, nil);
			return NO;
		}
#else
		ssize_t written = write(fd, cursor, remaining);
		if (written < 0) {
			if (errno == EINTR) continue;
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_write_failed",
				@"The verified snapshot could not be written.", nil, nil);
			return NO;
		}
		if (written == 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_write_failed",
				@"The verified snapshot could not be written.", nil, nil);
			return NO;
		}
#endif
		cursor += written;
		remaining -= (size_t)written;
	}
	return YES;
}

static BOOL MADVerifiedRawSeekStart(int fd, NSError **error) {
#if defined(_WIN32)
	if (_lseeki64(fd, 0, SEEK_SET) != 0) {
#else
	if (lseek(fd, 0, SEEK_SET) != (off_t)0) {
#endif
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"seek_failed",
			@"The verified file could not be read from the start.", nil, nil);
		return NO;
	}
	return YES;
}

static BOOL MADVerifiedPathExistsIncludingSymlink(NSString *path) {
#if defined(_WIN32)
	wchar_t *wide = MADVerifiedWidePath(path);
	if (wide == NULL) return NO;
	DWORD attributes = GetFileAttributesW(wide);
	free(wide);
	return attributes != INVALID_FILE_ATTRIBUTES;
#else
	struct stat st;
	return lstat(path.fileSystemRepresentation, &st) == 0;
#endif
}

/// Refuses an unexpected SQLite/journal/WAL/SHM sidecar beside a published
/// file.  A sidecar means the bytes are not a finalized publication.
static BOOL MADVerifiedCheckNoSidecars(NSString *path, NSString *reasonPrefix, NSString *generation, NSError **error) {
	for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
		NSString *sidecar = [path stringByAppendingString:suffix];
		if (MADVerifiedPathExistsIncludingSymlink(sidecar)) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage,
				@"structural_damage", [reasonPrefix stringByAppendingString:@"_unexpected_sidecar"],
				@"The published result has an unexpected SQLite sidecar file.",
				generation, nil);
			return NO;
		}
	}
	return YES;
}

static BOOL MADVerifiedOpenVerifiedFileReadOnly(NSURL *fileURL,
												NSString *reasonPrefix,
												MADVerifiedFileIdentity *outIdentity,
												int *outFD,
												NSError **error) {
	if (outFD != NULL) *outFD = -1;
	NSError *storageError = nil;
	if (![MADPrivateStorage validateManagedFileAtURL:fileURL error:&storageError]) {
		if (error) {
			*error = MADVerifiedErrorForStorage(storageError,
				[reasonPrefix stringByAppendingString:@"_unavailable"],
				@"The published result file is missing or not owner-private.");
		}
		return NO;
	}
	NSString *path = fileURL.path;
	int fd = MADVerifiedRawOpenReadOnly(path);
	if (fd < 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage",
			[reasonPrefix stringByAppendingString:@"_open_failed"],
			@"The published result file could not be opened safely.", nil, nil);
		return NO;
	}
	MADVerifiedFileIdentity identity = MADVerifiedIdentityFromFD(fd);
	if (!identity.valid) {
		MADVerifiedCloseFD(&fd);
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage",
			[reasonPrefix stringByAppendingString:@"_unsuitable"],
			@"The published result file is not a regular owner-private file.", nil, nil);
		return NO;
	}
#if !defined(_WIN32)
	struct stat st;
	if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode) ||
		(uint64_t)st.st_uid != (uint64_t)geteuid() || st.st_nlink != 1 ||
		(uint64_t)st.st_dev != identity.dev || (uint64_t)st.st_ino != identity.ino) {
		MADVerifiedCloseFD(&fd);
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage",
			[reasonPrefix stringByAppendingString:@"_identity_mismatch"],
			@"The published result file changed while it was being opened.", nil, nil);
		return NO;
	}
#endif
	if (outIdentity != NULL) *outIdentity = identity;
	if (outFD != NULL) *outFD = fd;
	else MADVerifiedCloseFD(&fd);
	return YES;
}

static NSString *MADVerifiedHexStringFromDigest(NSData *digest) {
	if (digest.length != 32) return nil;
	const uint8_t *bytes = (const uint8_t *)digest.bytes;
	static const char hex[] = "0123456789abcdef";
	char buffer[65];
	for (NSUInteger i = 0; i < 32; i++) {
		buffer[i * 2] = hex[(bytes[i] >> 4) & 0x0F];
		buffer[i * 2 + 1] = hex[bytes[i] & 0x0F];
	}
	buffer[64] = '\0';
	return [NSString stringWithUTF8String: buffer];
}

static BOOL MADVerifiedCancellationRequested(BOOL (^ _Nullable cancellation)(void)) {
	return cancellation != NULL && cancellation();
}

/// Operation-scoped cancellation on the calling thread: an export operation
/// installs its MADReportExportCancellation token around a verified-result
/// observation.  Unlike the handle's open-time callback, cancelling this token
/// stops only the current operation and never invalidates the handle or its
/// previously verified entries, so unrelated operations remain usable.
static BOOL MADVerifiedOperationCancellationRequested(void) {
	if ([MADReportExportCancellation currentCancellation] == nil) return NO;
	return [MADReportExportCancellation isCurrentCancelled];
}

static NSError *MADVerifiedCancelledError(void) {
	return MADVerifiedError(MADVerifiedResultErrorCancelled, @"cancelled", @"cancelled",
		@"The verified result operation was cancelled.", nil, nil);
}

/// Streams exactly `expectedLength` bytes from `fd` (starting at offset 0) and
/// checks the digest.  The descriptor is caller-owned and stays open.
static BOOL MADVerifiedHashDescriptor(int fd,
									  uint64_t expectedLength,
									  NSString *expectedSHA256,
									  BOOL (^ _Nullable cancellation)(void),
									  uint64_t *outObserved,
									  NSError **error) {
	if (outObserved != NULL) *outObserved = 0;
	if (!MADVerifiedRawSeekStart(fd, error)) return NO;
	BOOL (^effectiveCancellation)(void) = cancellation;
	if (__atomic_load_n(&gMADVerifiedTestInterlockInstalled, __ATOMIC_ACQUIRE) != 0) {
		effectiveCancellation = ^BOOL{
			MADVerifiedRunInterlock(@"row_hash_chunk");
			return MADVerifiedCancellationRequested(cancellation);
		};
	}
	uint64_t observed = 0;
	NSError *hashError = nil;
	NSData *digest = [MADStreamingSHA256 digestOfDescriptor:fd
											 expectedLength:expectedLength
										  hasExpectedLength:YES
													backend:MADStreamingSHA256BackendAutomatic
											   cancellation:effectiveCancellation
										  observedByteCount:&observed
													  error:&hashError];
	if (outObserved != NULL) *outObserved = observed;
	if (digest == nil) {
		if (hashError != nil &&
			[hashError.domain isEqualToString:MADStreamingSHA256ErrorDomain] &&
			hashError.code == MADStreamingSHA256ErrorCancelled) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorCancelled, @"cancelled", @"cancelled",
				@"The verified result operation was cancelled.", nil, hashError);
			return NO;
		}
		NSString *reason = @"row_file_hash_failed";
		BOOL lengthMismatch = NO;
		if (hashError != nil && [hashError.domain isEqualToString:MADStreamingSHA256ErrorDomain]) {
			if (hashError.code == MADStreamingSHA256ErrorPrematureEndOfInput) {
				reason = @"row_file_truncated";
				lengthMismatch = YES;
			} else if (hashError.code == MADStreamingSHA256ErrorUnexpectedAdditionalBytes) {
				reason = @"row_file_length_mismatch";
				lengthMismatch = YES;
			}
		}
		if (lengthMismatch) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", reason,
				@"The verified row database could not be hashed to the recorded length.", nil, hashError);
		} else {
			// A read/I/O/resource failure while streaming is not evidence of
			// corruption and must not be classified as a digest mismatch.
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, reason,
				@"The verified row database could not be hashed because of an I/O or resource failure.", nil, hashError);
		}
		return NO;
	}
	if (observed != expectedLength) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
			@"The verified row database length disagrees with the receipt.", nil, nil);
		return NO;
	}
	NSString *hex = MADVerifiedHexStringFromDigest(digest);
	if (hex == nil || ![hex isEqualToString:expectedSHA256]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_digest_mismatch",
			@"The verified row database digest disagrees with the receipt.", nil, nil);
		return NO;
	}
	return YES;
}

static BOOL MADVerifiedReadDescriptorBytes(int fd,
										   uint64_t expectedLength,
										   BOOL (^ _Nullable cancellation)(void),
										   NSData **outData,
										   NSError **error) {
	if (outData != NULL) *outData = nil;
	if (!MADVerifiedRawSeekStart(fd, error)) return NO;
	if (MADVerifiedConsumeTestMapReadFailure()) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_read_failed",
			@"The retained column map could not be read.", nil, nil);
		return NO;
	}
	if (expectedLength > (uint64_t)NSUIntegerMax) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"column_map_too_large",
			@"The retained column map is too large for this build.", nil, nil);
		return NO;
	}
	NSMutableData *data = [[NSMutableData alloc] initWithLength: (NSUInteger)expectedLength];
	uint8_t *bytes = (uint8_t *)data.mutableBytes;
	uint64_t total = 0;
	while (total < expectedLength) {
		if (MADVerifiedCancellationRequested(cancellation)) {
			if (error) *error = MADVerifiedCancelledError();
			return NO;
		}
		size_t chunk = (size_t)((expectedLength - total) > MADVerifiedIODefaultChunkBytes
			? MADVerifiedIODefaultChunkBytes : (expectedLength - total));
		long long n = MADVerifiedRawRead(fd, bytes + total, chunk);
		if (n < 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_read_failed",
				@"The retained column map could not be read.", nil, nil);
			return NO;
		}
		if (n == 0) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_length_mismatch",
				@"The retained column map is shorter than the receipt records.", nil, nil);
			return NO;
		}
		total += (uint64_t)n;
	}
	uint8_t extra = 0;
	long long extraRead = MADVerifiedRawRead(fd, &extra, 1);
	if (extraRead > 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_length_mismatch",
			@"The retained column map is longer than the receipt records.", nil, nil);
		return NO;
	}
	if (extraRead < 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_read_failed",
			@"The retained column map could not be read.", nil, nil);
		return NO;
	}
	if (outData != NULL) *outData = [data copy];
	return YES;
}

static NSString *MADVerifiedSHA256OfData(NSData *data, NSError **error) {
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendAutomatic error:error];
	if (hasher == nil) return nil;
	if (![hasher updateWithData:data error:error]) return nil;
	NSData *digest = [hasher finalizeDigestWithError:error];
	return digest != nil ? MADVerifiedHexStringFromDigest(digest) : nil;
}

/// Verify one retained map buffer against the receipt entry, parse it from the
/// verified bytes, validate its ordered columns/counts/marker and return the
/// observation for D2A's contextual validation.
static BOOL MADVerifiedValidateAndParseMapData(NSData *mapData,
											   MADReceiptV3ResultEntry *entry,
											   NSDictionary **outPlist,
											   MADReceiptV3MapObservation **outObservation,
											   NSError **error) {
	if (outPlist != NULL) *outPlist = nil;
	if (outObservation != NULL) *outObservation = nil;
	NSPropertyListFormat format = 0;
	NSError *plistError = nil;
	id plistObject = [NSPropertyListSerialization propertyListWithData: mapData
															   options: NSPropertyListImmutable
																format: &format
																 error: &plistError];
	if (![plistObject isKindOfClass:[NSDictionary class]] || format != NSPropertyListBinaryFormat_v1_0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_malformed",
			@"The retained column map is not a readable binary property list.", entry.generation, plistError);
		return NO;
	}
	NSDictionary *plist = (NSDictionary *)plistObject;
	id storedRowFile = plist[@"urlFastCache"];
	if (![storedRowFile isKindOfClass:[NSString class]] || ![storedRowFile isEqualToString: entry.rowFile]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_row_file_name_mismatch",
			@"The retained column map names a different row database.", entry.generation, nil);
		return NO;
	}
	NSUInteger mapRowCount = 0;
	if (!MADNumberGetStrictUnsignedInteger(plist[@"rowCounter"], &mapRowCount) || (uint64_t)mapRowCount != entry.rowCount) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_row_count_mismatch",
			@"The retained column map row count disagrees with the receipt.", entry.generation, nil);
		return NO;
	}
	id columnKeysObject = plist[@"columnKeys"];
	id columnsObject = plist[@"columns"];
	if (![columnKeysObject isKindOfClass:[NSArray class]] || ![columnsObject isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
			@"The retained column map has an invalid column structure.", entry.generation, nil);
		return NO;
	}
	NSArray *columnKeys = (NSArray *)columnKeysObject;
	NSDictionary *columns = (NSDictionary *)columnsObject;
	if (columnKeys.count != entry.columns.count || columns.count != columnKeys.count) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_count_mismatch",
			@"The retained column map column count disagrees with the receipt.", entry.generation, nil);
		return NO;
	}
	NSMutableSet<NSString *> *seenKeys = [NSMutableSet setWithCapacity:columnKeys.count];
	for (NSUInteger i = 0; i < columnKeys.count; i++) {
		id keyObject = columnKeys[i];
		if (![keyObject isKindOfClass:[NSString class]] || ((NSString *)keyObject).length == 0 || [seenKeys containsObject:keyObject]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has an invalid or duplicate column key.", entry.generation, nil);
			return NO;
		}
		[seenKeys addObject:keyObject];
		NSString *physicalKey = (NSString *)keyObject;
		id columnObject = columns[physicalKey];
		if (![columnObject isKindOfClass:[NSDictionary class]]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has no metadata for a column.", entry.generation, nil);
			return NO;
		}
		NSDictionary *columnPlist = (NSDictionary *)columnObject;
		MADReceiptV3Column *receiptColumn = entry.columns[i];
		id identifier = columnPlist[@"identifier"];
		if (![identifier isKindOfClass:[NSString class]] || ![identifier isEqualToString: receiptColumn.key]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_identifier_mismatch",
				@"The retained column map column identifier disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		id typeValue = columnPlist[@"type"];
		if (![typeValue isKindOfClass:[NSNumber class]] || MADNumberIsBoolean((NSNumber *)typeValue)) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map column type is invalid.", entry.generation, nil);
			return NO;
		}
		long long rawType = [(NSNumber *)typeValue longLongValue];
		if (rawType < MADDataTypeBit || rawType > MADDataTypeNull) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_type_mismatch",
				@"The retained column map column type disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		MADDataType logicalType = (MADDataType)rawType;
		if (![NSStringFromMADDataType(logicalType) isEqualToString: receiptColumn.type]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_type_mismatch",
				@"The retained column map column type disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		NSString *encoding = MADReceiptV3EncodingForDataTypeToken(NSStringFromMADDataType(logicalType));
		if (encoding == nil || ![encoding isEqualToString: receiptColumn.encoding]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_encoding_mismatch",
				@"The retained column map column encoding disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		NSUInteger mapPrecision = 0;
		id precisionValue = columnPlist[@"dataPercision"];
		if (precisionValue != nil) {
			if (!MADNumberGetStrictUnsignedInteger(precisionValue, &mapPrecision) ||
				mapPrecision > 2147483647UL || ((logicalType == MADDataTypeDecimal || logicalType == MADDataTypeNumber) && mapPrecision > 38UL)) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
					@"The retained column map column scale is invalid.", entry.generation, nil);
				return NO;
			}
		}
		BOOL numericType = (logicalType == MADDataTypeDecimal || logicalType == MADDataTypeNumber);
		if (numericType) {
			BOOL receiptHasScale = receiptColumn.hasScale;
			BOOL match = (mapPrecision > 0)
				? (receiptHasScale && receiptColumn.scale == (NSInteger)mapPrecision)
				: (!receiptHasScale);
			if (!match) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_scale_mismatch",
					@"The retained column map column scale disagrees with the receipt.", entry.generation, nil);
				return NO;
			}
		} else if (receiptColumn.hasScale) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_column_scale_mismatch",
				@"The retained column map column scale disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		id fieldName = columnPlist[@"fieldName"];
		if (fieldName != nil && ![fieldName isKindOfClass:[NSString class]]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has a non-string field name.", entry.generation, nil);
			return NO;
		}
		id caption = columnPlist[@"caption"];
		if (caption != nil && ![caption isKindOfClass:[NSString class]]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has a non-string caption.", entry.generation, nil);
			return NO;
		}
		id nativeType = columnPlist[@"nativeType"];
		if (nativeType != nil && (![nativeType isKindOfClass:[NSNumber class]] || MADNumberIsBoolean((NSNumber *)nativeType))) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"column_map_structure_invalid",
				@"The retained column map has an invalid native type.", entry.generation, nil);
			return NO;
		}
	}
	if (plist[@"madPublication"] == nil) {
		if (outObservation != NULL) *outObservation = [MADReceiptV3MapObservation observationWithNoMarker];
	} else if (![plist[@"madPublication"] isKindOfClass:[NSDictionary class]]) {
		if (outObservation != NULL) *outObservation = [MADReceiptV3MapObservation observationWithMalformedMarker];
	} else {
		NSError *markerError = nil;
		MADReceiptV3MapMarker *marker = [MADReceiptV3MapMarker markerWithDictionary:(NSDictionary *)plist[@"madPublication"] error:&markerError];
		if (outObservation != NULL) {
			*outObservation = marker != nil
				? [MADReceiptV3MapObservation observationWithMarker:marker]
				: [MADReceiptV3MapObservation observationWithMalformedMarker];
		}
	}
	if (outPlist != NULL) *outPlist = plist;
	return YES;
}

static BOOL MADVerifiedVerifyMapFile(NSURL *mapURL,
									 MADReceiptV3ResultEntry *entry,
									 BOOL (^ _Nullable cancellation)(void),
									 NSData **outMapData,
									 MADReceiptV3MapObservation **outObservation,
									 uint64_t *outBytesVerified,
									 NSError **error) {
	if (outMapData != NULL) *outMapData = nil;
	if (outObservation != NULL) *outObservation = nil;
	NSString *path = mapURL.path;
	if (entry.integrity.columnMapBytes > MADVerifiedMaximumColumnMapBytesValue()) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"column_map_too_large",
			@"The retained column map is too large for this build.", entry.generation, nil);
		return NO;
	}
	if (!MADVerifiedCheckNoSidecars(path, @"column_map", entry.generation, error)) return NO;
	MADVerifiedFileIdentity identity;
	int fd = -1;
	if (!MADVerifiedOpenVerifiedFileReadOnly(mapURL, @"column_map", &identity, &fd, error)) return NO;
	BOOL ok = NO;
	@try {
		if (identity.size != entry.integrity.columnMapBytes) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_length_mismatch",
				@"The retained column map length disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		NSData *mapData = nil;
		if (!MADVerifiedReadDescriptorBytes(fd, entry.integrity.columnMapBytes, cancellation, &mapData, error)) return NO;
		MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
		if (!MADVerifiedFileIdentityEqual(&identity, &after)) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_changed_during_verification",
				@"The retained column map changed while it was being verified.", entry.generation, nil);
			return NO;
		}
		NSError *hashError = nil;
		NSString *digest = MADVerifiedSHA256OfData(mapData, &hashError);
		if (digest == nil) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_hash_failed",
				@"The retained column map could not be hashed.", entry.generation, hashError);
			return NO;
		}
		if (![digest isEqualToString: entry.integrity.columnMapSha256]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"column_map_digest_mismatch",
				@"The retained column map digest disagrees with the receipt.", entry.generation, nil);
			return NO;
		}
		MADVerifiedRunInterlock(@"map_hashed_before_parse");
		if (MADVerifiedCancellationRequested(cancellation)) {
			if (error) *error = MADVerifiedCancelledError();
			return NO;
		}
		NSDictionary *plist = nil;
		MADReceiptV3MapObservation *observation = nil;
		if (!MADVerifiedValidateAndParseMapData(mapData, entry, &plist, &observation, error)) return NO;
		MADReceiptV3MapObservation *withDigest = [[MADReceiptV3MapObservation alloc]
			initWithMarkerState: observation.markerState
						 marker: observation.marker
		observedColumnMapSha256: digest
		 observedColumnMapBytes: @(entry.integrity.columnMapBytes)];
		if (outMapData != NULL) *outMapData = mapData;
		if (outObservation != NULL) *outObservation = withDigest;
		if (outBytesVerified != NULL) *outBytesVerified += mapData.length;
		ok = YES;
	} @finally {
		MADVerifiedCloseFD(&fd);
	}
	return ok;
}

/// Copies the source descriptor byte-for-byte into the owner-private temporary
/// file while streaming SHA-256, refusing length/digest disagreement.
static BOOL MADVerifiedCopyAndHashToSnapshot(int sourceFD,
											 uint64_t expectedLength,
											 NSString *expectedSHA256,
											 NSURL *temporaryURL,
											 BOOL (^ _Nullable cancellation)(void),
											 uint64_t *outCopied,
											 NSError **error) {
	if (outCopied != NULL) *outCopied = 0;
	if (!MADVerifiedRawSeekStart(sourceFD, error)) return NO;
	int writeFD = MADVerifiedRawOpenWriteOnly(temporaryURL.path);
	if (writeFD < 0) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_create_failed",
			@"The verified snapshot could not be created.", nil, nil);
		return NO;
	}
	MADStreamingSHA256 *hasher = [[MADStreamingSHA256 alloc] initWithBackend:MADStreamingSHA256BackendAutomatic error:error];
	uint8_t *buffer = (uint8_t *)malloc(MADVerifiedIODefaultChunkBytes);
	if (hasher == nil || buffer == NULL) {
		if (error != NULL && *error == NULL) {
			*error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_create_failed",
				@"The verified snapshot could not be created.", nil, nil);
		}
		free(buffer);
		MADVerifiedCloseFD(&writeFD);
		return NO;
	}
	BOOL ok = NO;
	@try {
		uint64_t total = 0;
		for (;;) {
			if (MADVerifiedCancellationRequested(cancellation)) {
				if (error) *error = MADVerifiedCancelledError();
				return NO;
			}
			size_t want = 0;
			if (total < expectedLength) {
				uint64_t remaining = expectedLength - total;
				want = (size_t)(remaining > MADVerifiedIODefaultChunkBytes ? MADVerifiedIODefaultChunkBytes : remaining);
			} else if (total == expectedLength) {
				want = 1; // probe for additional bytes beyond the checked length
			} else {
				break;
			}
			long long n = MADVerifiedRawRead(sourceFD, buffer, want);
			if (n < 0) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"row_file_read_failed",
					@"The row database could not be read for the verified snapshot.", nil, nil);
				return NO;
			}
			if (n == 0) {
				if (total < expectedLength) {
					if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
						@"The row database is shorter than the receipt records.", nil, nil);
					return NO;
				}
				break;
			}
			if (total + (uint64_t)n > expectedLength) {
				if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
					@"The row database is longer than the receipt records.", nil, nil);
				return NO;
			}
			NSError *hashCause = nil;
			if (![hasher updateWithBytes:buffer length:(NSUInteger)n cancellation:cancellation error:&hashCause]) {
				if (error != NULL) {
					if (hashCause != nil && MADVerifiedErrorIsCancellation(hashCause)) {
						*error = MADVerifiedError(MADVerifiedResultErrorCancelled, @"cancelled", @"cancelled",
							@"The verified result operation was cancelled.", nil, hashCause);
					} else if (hashCause != nil) {
						*error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_hash_failed",
							@"The row database could not be hashed for the verified snapshot.", nil, hashCause);
					} else {
						*error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_hash_failed",
							@"The row database could not be hashed for the verified snapshot.", nil, nil);
					}
				}
				return NO;
			}
			NSError *writeCause = nil;
			if (!MADVerifiedRawWriteAll(writeFD, buffer, (size_t)n, &writeCause)) {
				if (error != NULL) {
					*error = writeCause ?: MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_write_failed",
						@"The verified snapshot could not be written.", nil, nil);
				}
				return NO;
			}
			total += (uint64_t)n;
		}
		if (total != expectedLength) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
				@"The row database length disagrees with the receipt.", nil, nil);
			return NO;
		}
		NSError *finalizeCause = nil;
		NSData *digest = [hasher finalizeDigestWithError:&finalizeCause];
		if (digest == nil) {
			if (error != NULL) {
				*error = finalizeCause ?: MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_hash_failed",
					@"The row database could not be hashed for the verified snapshot.", nil, nil);
			}
			return NO;
		}
		NSString *hex = MADVerifiedHexStringFromDigest(digest);
		if (hex == nil || ![hex isEqualToString:expectedSHA256]) {
			if (error) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_digest_mismatch",
				@"The verified row database digest disagrees with the receipt.", nil, nil);
			return NO;
		}
		// Finalize while still in the normal flow so a close failure reliably
		// controls this function's return value on every runtime (Windows
		// outlined @finally bodies do not propagate assignments to captured
		// locals back to the caller's return value).
		int closeResult = -1;
#if defined(_WIN32)
		closeResult = _close(writeFD);
#else
		closeResult = close(writeFD);
#endif
		writeFD = -1;
		if (MADVerifiedConsumeTestSnapshotCloseFailure() && closeResult == 0) {
			closeResult = EIO;
		}
		if (closeResult != 0) {
			if (error != NULL && *error == NULL) {
				*error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_close_failed",
					@"The verified snapshot could not be closed.", nil, nil);
			}
			return NO;
		}
		if (outCopied != NULL) *outCopied = total;
		ok = YES;
	} @finally {
		free(buffer);
		if (writeFD >= 0) {
#if defined(_WIN32)
			_close(writeFD);
#else
			close(writeFD);
#endif
		}
	}
	return ok;
}

#pragma mark - Evidence, options and public entry snapshots

@implementation MADVerifiedResultEvidence
- (instancetype)initWithExecutionDefinitionDigest:(NSString *)executionDefinitionDigest
							executionContextKeyId:(NSString *)executionContextKeyId
						 executionContextBinding:(NSString *)executionContextBinding
								   expectedSources:(NSArray<MADReceiptV3Source *> *)expectedSources
						  requiredNodeIdentifiers:(NSArray<NSString *> *)requiredNodeIdentifiers
								parameterDeclared:(NSNumber *)parameterDeclared
					   parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
					   parameterValueFingerprint:(MADReceiptV3Fingerprint *)parameterValueFingerprint
					   currentDocumentRevision:(NSString *)currentDocumentRevisionSha256 {
	if (self = [super init]) {
		_executionDefinitionDigest = [executionDefinitionDigest copy];
		_executionContextKeyId = [executionContextKeyId copy];
		_executionContextBinding = [executionContextBinding copy];
		_expectedSources = [expectedSources copy];
		_requiredNodeIdentifiers = [requiredNodeIdentifiers copy];
		_parameterDeclared = [parameterDeclared copy];
		_parameterDeclarationDigest = [parameterDeclarationDigest copy];
		_parameterValueFingerprint = parameterValueFingerprint;
		_currentDocumentRevisionSha256 = [currentDocumentRevisionSha256 copy];
	}
	return self;
}
+ (MADVerifiedResultEvidence *)evidenceCapturingDocumentRevision:(NSString *)documentRevisionSha256
												parameterDeclared:(NSNumber *)parameterDeclared
									   parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
									   parameterValueFingerprint:(MADReceiptV3Fingerprint *)parameterValueFingerprint {
	return [[self alloc] initWithExecutionDefinitionDigest:nil
									 executionContextKeyId:nil
								  executionContextBinding:nil
											expectedSources:nil
								   requiredNodeIdentifiers:nil
										 parameterDeclared:parameterDeclared
								parameterDeclarationDigest:parameterDeclarationDigest
								parameterValueFingerprint:parameterValueFingerprint
								currentDocumentRevision:documentRevisionSha256];
}
@end

@implementation MADVerifiedResultOptions
- (instancetype)init {
	if (self = [super init]) {
		_adapter = MADVerifiedResultAdapterAutomatic;
		_lockTimeout = -1;
		_closeTimeout = 5.0;
		_verificationDepth = MADVerifiedResultVerificationDepthContentVerified;
	}
	return self;
}
@end

@interface MADVerifiedResultEntry ()
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *rowFile;
@property (nonatomic, readwrite, copy) NSString *columnMapFile;
@property (nonatomic, readwrite) uint64_t rowCount;
@property (nonatomic, readwrite) uint64_t declaredRowCount;
@property (nonatomic, readwrite, copy, nullable) NSNumber *observedRowCount;
@property (nonatomic, readwrite) MADVerifiedResultStructureState structureState;
@property (nonatomic, readwrite) BOOL structurallyAvailable;
@property (nonatomic, readwrite) BOOL tableKindVerified;
@property (nonatomic, readwrite) BOOL physicalSchemaVerified;
@property (nonatomic, readwrite, copy) NSArray<MADReceiptV3Column *> *columns;
@property (nonatomic, readwrite) BOOL rowContentVerified;
@property (nonatomic, readwrite) BOOL rowContentDigestVerified;
@property (nonatomic, readwrite) MADVerifiedResultContentState contentVerificationState;
@property (nonatomic, readwrite, copy, nullable) NSData *verifiedColumnMapData;
@property (nonatomic, readwrite, copy, nullable) NSString *observedRowFileSha256;
@property (nonatomic, readwrite) uint64_t observedRowFileBytes;
@property (nonatomic, readwrite, copy, nullable) NSString *observedColumnMapSha256;
@property (nonatomic, readwrite) uint64_t observedColumnMapBytes;
@end

@implementation MADVerifiedEntryIdentity

- (instancetype)initWithQueryIdentifier:(NSString *)queryIdentifier
                             generation:(NSString *)generation
                          rowFileSha256:(NSString *)rowFileSha256
                           rowFileBytes:(uint64_t)rowFileBytes
                        columnMapSha256:(NSString *)columnMapSha256
                         columnMapBytes:(uint64_t)columnMapBytes
                          publicationId:(NSString *)publicationId
                         metadataSha256:(NSString *)metadataSha256
                       rowStorageFormat:(NSString *)rowStorageFormat
                      rowStorageVersion:(NSInteger)rowStorageVersion
                   requiredCapabilities:(NSArray<NSString *> *)requiredCapabilities
                 columnContractTokens:(NSArray<NSString *> *)columnContractTokens
           parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
        parameterValueFingerprintDigest:(NSString *)parameterValueFingerprintDigest
                     verificationClass:(NSString *)verificationClass {
	if (self = [super init]) {
		_queryIdentifier = [queryIdentifier copy] ?: @"";
		_generation = [generation copy] ?: @"";
		_rowFileSha256 = [rowFileSha256 copy];
		_rowFileBytes = rowFileBytes;
		_columnMapSha256 = [columnMapSha256 copy];
		_columnMapBytes = columnMapBytes;
		_publicationId = [publicationId copy];
		_metadataSha256 = [metadataSha256 copy];
		_rowStorageFormat = [rowStorageFormat copy];
		_rowStorageVersion = rowStorageVersion;
		_requiredCapabilities = [(requiredCapabilities ?: @[]) copy];
		_columnContractTokens = [(columnContractTokens ?: @[]) copy];
		_parameterDeclarationDigest = [parameterDeclarationDigest copy];
		_parameterValueFingerprintDigest = [parameterValueFingerprintDigest copy];
		_verificationClass = [verificationClass copy] ?: MADVerifiedLayoutVerificationClassUnbound;
	}
	return self;
}

@end

@implementation MADVerifiedResultEntry
@end

@interface MADVerifiedResultEntryObservation ()
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy, nullable) NSNumber *declaredRowCount;
@property (nonatomic, readwrite, copy, nullable) NSNumber *observedRowCount;
@property (nonatomic, readwrite) MADVerifiedResultStructureState structureState;
@property (nonatomic, readwrite) BOOL structurallyAvailable;
@property (nonatomic, readwrite) BOOL tableKindVerified;
@property (nonatomic, readwrite) BOOL physicalSchemaVerified;
@property (nonatomic, readwrite) BOOL rowContentDigestVerified;
@property (nonatomic, readwrite) MADVerifiedResultContentState contentVerificationState;
@property (nonatomic, readwrite, copy, nullable) NSError *failureError;
@property (nonatomic, readwrite) BOOL rowConsumptionPermitted;
@end

@implementation MADVerifiedResultEntryObservation
@end

@interface MADVerifiedResultObservation ()
@property (nonatomic, readwrite) MADVerifiedResultOperation operation;
@property (nonatomic, readwrite, copy) NSString *publicationId;
@property (nonatomic, readwrite, copy) NSString *metadataSha256;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *selectedQueryIdentifiers;
@property (nonatomic, readwrite, copy) NSArray<MADVerifiedResultEntryObservation *> *entries;
@property (nonatomic, readwrite) BOOL metadataValidated;
@property (nonatomic, readwrite) BOOL wholePublicationMapsVerified;
@property (nonatomic, readwrite) MADReceiptV3CheckedFacts checkedFacts;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readwrite) BOOL selectionCurrent;
@property (nonatomic, readwrite) BOOL structurallyAvailable;
@property (nonatomic, readwrite) BOOL contentVerified;
@property (nonatomic, readwrite) BOOL mayConsumeRows;
@property (nonatomic, readwrite, copy, nullable) NSString *rowConsumptionRefusalReason;
@property (nonatomic, readwrite, copy, nullable) NSError *failureError;
@property (nonatomic, readwrite) BOOL cancelled;
@property (nonatomic, readwrite) uint64_t totalMapBytesVerified;
@property (nonatomic, readwrite) uint64_t totalRowBytesHashed;
@property (nonatomic, readwrite) uint64_t totalSnapshotBytesCopied;
@property (nonatomic, readwrite) uint64_t mapBytesVerifiedDuringObservation;
@property (nonatomic, readwrite) uint64_t rowBytesHashedDuringObservation;
@property (nonatomic, readwrite) uint64_t snapshotBytesCopiedDuringObservation;
@property (nonatomic, readwrite, copy) NSString *handleIdentifier;
@property (nonatomic, readwrite) uint64_t stateEpoch;
@end

@implementation MADVerifiedResultObservation
- (nullable MADVerifiedResultEntryObservation *)entryObservationForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier == nil) return nil;
	for (MADVerifiedResultEntryObservation *entry in _entries) {
		if ([entry.queryIdentifier isEqualToString:queryIdentifier]) return entry;
	}
	return nil;
}
@end

#pragma mark - Internal state and lease

/// Deferred notification queue: invalidation/cancellation publishes state under
/// internal locks, returns handler blocks here, and the outermost operation runs
/// them only after releasing verification/handle locks.
@interface MADVerifiedPendingActions : NSObject {
	NSMutableArray<void (^)(void)> *_blocks;
}
- (void)addBlock:(void (^)(void))block;
- (NSArray<void (^)(void)> *)drainBlocks;
- (void)absorbActions:(MADVerifiedPendingActions *)other;
- (void)run;
@end

@implementation MADVerifiedPendingActions
- (instancetype)init {
	if (self = [super init]) {
		_blocks = [[NSMutableArray alloc] init];
	}
	return self;
}
- (void)addBlock:(void (^)(void))block {
	if (block != nil) {
		@synchronized (self) {
			[_blocks addObject:[block copy]];
		}
	}
}
- (NSArray<void (^)(void)> *)drainBlocks {
	@synchronized (self) {
		NSArray<void (^)(void)> *blocks = [_blocks copy];
		[_blocks removeAllObjects];
		return blocks;
	}
}
- (void)absorbActions:(MADVerifiedPendingActions *)other {
	if (other == nil) return;
	NSArray<void (^)(void)> *blocks = [other drainBlocks];
	if (blocks.count == 0) return;
	@synchronized (self) {
		[_blocks addObjectsFromArray:blocks];
	}
}
- (void)run {
	NSArray<void (^)(void)> *blocks = [self drainBlocks];
	for (void (^block)(void) in blocks) {
		block();
	}
}
@end

static NSString * const MADVerifiedActionStackThreadKey = @"MADVerifiedPendingActionStack";

/// Callback queues are thread-local and nested.  A nested verification or
/// invalidation joins its enclosing outer operation's queue so no handler runs
/// while any verification/handle/lease lock remains held in the call chain.
/// Core lock order is:
///   state.verificationLock -> handle._lock -> lease._leaseLock.
/// Callback handlers run after those core locks are released.  Reader/table
/// locks are never held while acquiring state.verificationLock or handle._lock
/// or while performing full lease revalidation; readers may perform the short
/// leaf state checks lease.isValid/failureError (which take only
/// lease._leaseLock) while holding their reader lock.
static MADVerifiedPendingActions *MADVerifiedActionScopeBegin(void) {
	NSMutableDictionary *dictionary = [NSThread currentThread].threadDictionary;
	NSMutableArray *stack = dictionary[MADVerifiedActionStackThreadKey];
	if (![stack isKindOfClass:[NSMutableArray class]]) {
		stack = [[NSMutableArray alloc] init];
		dictionary[MADVerifiedActionStackThreadKey] = stack;
	}
	MADVerifiedPendingActions *actions = [[MADVerifiedPendingActions alloc] init];
	[stack addObject:actions];
	return actions;
}

static MADVerifiedPendingActions *MADVerifiedEnsureActionScope(MADVerifiedPendingActions * __strong *slot) {
	if (slot != NULL && *slot == nil) {
		*slot = MADVerifiedActionScopeBegin();
	}
	return slot != NULL ? *slot : nil;
}

static void MADVerifiedActionScopeEnd(MADVerifiedPendingActions *actions) {
	if (actions == nil) return;
	NSMutableDictionary *dictionary = [NSThread currentThread].threadDictionary;
	NSMutableArray *stack = dictionary[MADVerifiedActionStackThreadKey];
	if (stack.count > 0 && stack.lastObject == actions) {
		[stack removeLastObject];
		if (stack.count > 0) {
			MADVerifiedPendingActions *parent = stack.lastObject;
			[parent absorbActions:actions];
			return;
		}
		[actions run];
		return;
	}
	// Not the current top (should not occur for balanced scopes); run only after
	// the caller has released its locks.
	[actions run];
}

@class MADVerifiedEntryState;
@interface MADVerifiedResultLease : NSObject <MADVerifiedRowLease>
- (instancetype)initWithHandle:(MADVerifiedResult *)handle
					   entry:(id)entryState
				   generation:(NSString *)generation;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly) MADVerifiedEntryState *verifiedEntryState;
- (nullable void (^)(void))markInvalidWithError:(NSError *)error;
- (BOOL)tryReserveAdmission;
- (void)releaseAdmissionCount;
@end

@interface MADVerifiedEntryState : NSObject
@property (nonatomic, strong) MADReceiptV3ResultEntry *receiptEntry;
@property (nonatomic, copy) NSString *queryIdentifier;
@property (nonatomic, copy) NSString *generation;
@property (nonatomic, strong) NSURL *rowURL;
@property (nonatomic, strong) NSURL *mapURL;
@property (nonatomic, readonly) NSRecursiveLock *verificationLock;
@property (nonatomic, assign) BOOL rowContentVerified;
/// Internal D2B digest fact, kept distinct from consumer-facing content state.
@property (nonatomic, assign) BOOL digestVerified;
@property (nonatomic, assign) BOOL invalid;
@property (nonatomic, strong, nullable) NSError *invalidError;
/// Structural observation state for the current verification epoch.
@property (nonatomic, assign) MADVerifiedResultStructureState structureState;
@property (nonatomic, strong, nullable) NSNumber *observedRowCount;
@property (nonatomic, assign) BOOL tableKindVerified;
@property (nonatomic, assign) BOOL physicalSchemaVerified;
@property (nonatomic, strong, nullable) NSError *structureError;
@property (nonatomic, assign) int rowFD;
@property (nonatomic, assign) int snapshotFD;
@property (nonatomic, assign) MADVerifiedFileIdentity rowIdentity;
@property (nonatomic, assign) MADVerifiedFileIdentity snapshotIdentity;
@property (nonatomic, strong, nullable) NSURL *snapshotURL;
@property (nonatomic, strong, nullable) NSData *mapData;
@property (nonatomic, copy, nullable) NSString *sqliteFilename;
@property (nonatomic, strong, nullable) NSURL *boundDatabaseURL;
@property (nonatomic, assign) MADVerifiedResultAdapter rowAdapter;
@property (nonatomic, copy, nullable) NSString *observedRowFileSha256;
@property (nonatomic, assign) uint64_t observedRowFileBytes;
@property (nonatomic, copy, nullable) NSString *observedColumnMapSha256;
@property (nonatomic, assign) uint64_t observedColumnMapBytes;
@property (nonatomic, strong, nullable) MADPrivateVerifiedReaderClaim *readerClaim;
@end

@implementation MADVerifiedEntryState
- (instancetype)init {
	if (self = [super init]) {
		_rowFD = -1;
		_snapshotFD = -1;
		_verificationLock = [[NSRecursiveLock alloc] init];
	}
	return self;
}
@end

@interface MADVerifiedResult () <MADVerifiedRowSource> {
	NSRecursiveLock *_lock;
	NSString *_publicationId;
	NSString *_rootGeneration;
	NSString *_metadataSha256;
	MADReceiptV3Receipt *_receipt;
	NSData *_receiptData;
	MADVerifiedResultEvidence *_evidence;
	MADVerifiedResultOptions *_options;
	NSArray<MADVerifiedEntryState *> *_orderedEntries;
	NSDictionary<NSString *, MADVerifiedEntryState *> *_entriesByQueryIdentifier;
	NSDictionary<NSString *, MADVerifiedEntryState *> *_entriesByGeneration;
	NSMutableArray<MADPublicationPin *> *_pins;
	NSMutableSet<MADVerifiedResultLease *> *_activeLeases;
	NSMutableSet<NSString *> *_selectedQueryIdentifiers;
	BOOL _metadataValidated;
	BOOL _wholePublicationMapsVerified;
	BOOL _closed;
	BOOL _closing;
	BOOL _invalidated;
	BOOL _cleanupStarted;
	BOOL _cleanupFinished;
	NSError *_failureError;
	NSArray<NSString *> *_warnings;
	MADReceiptV3CheckedFacts _checkedFacts;
	MADVerifiedResultAdapter _adapterUsed;
	NSURL *_snapshotDirectoryURL;
	BOOL (^_cancellation)(void);
	uint64_t _totalMapBytesVerified;
	uint64_t _totalRowBytesVerified;
	uint64_t _totalSnapshotBytesCopied;
	uint64_t _reservedMapBytes;
	uint64_t _peakReservedMapBytes;
	NSUInteger _openConnectionCount;
	NSUInteger _pendingConnectionCount;
	NSUInteger _activeVerifications;
	MADReceiptV3VerificationState _verificationState;
	NSString *_descriptorPathPrefix;
	NSString *_handleIdentifier;
	uint64_t _stateEpoch;
	NSArray<NSString *> *_selectedOrderedQueryIdentifiers;
}
- (void)bumpStateEpochLocked;
- (MADVerifiedResultContentState)contentStateForEntryStateLocked:(MADVerifiedEntryState *)state
												selectionCurrent:(BOOL)selectionCurrent;
- (MADVerifiedResultEntryObservation *)entryObservationForState:(MADVerifiedEntryState *)state
											   selectionCurrent:(BOOL)selectionCurrent
											metadataValidated:(BOOL)metadataValidated
													 operation:(MADVerifiedResultOperation)operation;
- (nullable MADDataTableFast *)loadVerifiedTableForEntryState:(MADVerifiedEntryState *)state
														 fresh:(BOOL)fresh
										 structuralObservation:(MADDataTableStructuralObservation * _Nullable * _Nullable)outObservation
													  failure:(NSError * _Nullable __autoreleasing * _Nullable)outFailure
													  class:(MADVerifiedFailureClass *)outClass
									  operationCancellation:(nullable BOOL (^)(void))operationCancellation;
- (BOOL)verifyEntryState:(MADVerifiedEntryState *)state
				   fresh:(BOOL)fresh
	   operationCancellation:(nullable BOOL (^)(void))operationCancellation
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (void)recordStructuralObservation:(MADDataTableStructuralObservation *)tableObservation
						  forState:(MADVerifiedEntryState *)state
							 error:(NSError *)classifiedError
							  class:(MADVerifiedFailureClass)failureClass;
- (void)markStateStructureUnavailable:(MADVerifiedEntryState *)state error:(NSError *)error;
- (void)recordStructureFailureForState:(MADVerifiedEntryState *)state
								 error:(NSError *)classifiedError
								 class:(MADVerifiedFailureClass)failureClass;
- (nullable MADVerifiedResultLease *)leaseForEntryState:(MADVerifiedEntryState *)state
								   fresh:(BOOL)fresh
								   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)revalidateLease:(MADVerifiedResultLease *)lease
				  fresh:(BOOL)fresh
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)revalidateEntryState:(MADVerifiedEntryState *)state
					   fresh:(BOOL)fresh
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)revalidateEntryState:(MADVerifiedEntryState *)state
					   fresh:(BOOL)fresh
		   operationCancellation:(nullable BOOL (^)(void))operationCancellation
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)revalidateEntryStateLocked:(MADVerifiedEntryState *)state
							 fresh:(BOOL)fresh
					  actionsSlot:(MADVerifiedPendingActions * __strong *)actionsSlot
		   operationCancellation:(nullable BOOL (^)(void))operationCancellation
							 error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)validatePathStateForEntryState:(MADVerifiedEntryState *)state
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)validatePathStateLockedForEntryState:(MADVerifiedEntryState *)state
								 actionsSlot:(MADVerifiedPendingActions * __strong *)actionsSlot
									   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (nullable MADDatabaseConnection *)newConnectionForLease:(MADVerifiedResultLease *)lease
													error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (nullable id<MADVerifiedConnectionAdmission>)admitConnectionForLease:(MADVerifiedResultLease *)lease
													   sqliteFilename:(NSString *)sqliteFilename
													 boundDatabaseURL:(NSURL *)boundDatabaseURL
																 error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)validatePendingAdmissionForLease:(MADVerifiedResultLease *)lease
						   sqliteFilename:(NSString *)sqliteFilename
						 boundDatabaseURL:(NSURL *)boundDatabaseURL
						  includePathState:(BOOL)includePathState
									  error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)admissionDidOpenForLease:(MADVerifiedResultLease *)lease;
- (void)admissionDidFinishForLease:(MADVerifiedResultLease *)lease wasOpen:(BOOL)wasOpen;
- (void)leaseDidEnd:(MADVerifiedResultLease *)lease;
- (void)markEntryInvalid:(MADVerifiedEntryState *)state
				   error:(NSError *)error
				 actions:(MADVerifiedPendingActions *)actions;
- (void)markHandleCancelledWithError:(NSError *)error
							 actions:(MADVerifiedPendingActions *)actions;
- (void)markAllLeasesInvalidWithError:(NSError *)error
							  actions:(MADVerifiedPendingActions *)actions;
- (BOOL)reserveMapBytes:(uint64_t)bytes error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (void)releaseMapBytes:(uint64_t)bytes;
- (NSArray<MADVerifiedResultLease *> *)snapshotLeasesForEntry:(nullable MADVerifiedEntryState *)state;
- (void)finishVerifyEntryStateCleanupCounted:(BOOL)countedVerification
									 actions:(MADVerifiedPendingActions *)actions;
@end

// The Windows GNUstep Objective-C toolchain in this baseline outlines @finally
// bodies without a usable self capture.  Call through captured locals with a C
// helper instead of referencing self or instance variables inside @finally.
static void MADVerifiedFinishEntryVerification(MADVerifiedResult *handle,
											   BOOL countedVerification,
											   MADVerifiedPendingActions *actions) {
	[handle finishVerifyEntryStateCleanupCounted:countedVerification actions:actions];
}

@implementation MADVerifiedResultLease {
	NSRecursiveLock *_leaseLock;
	MADVerifiedResult *_handle;
	MADVerifiedEntryState *_entryState;
	NSString *_generation;
	BOOL _valid;
	BOOL _invalidated;
	BOOL _ended;
	BOOL _consumerReleased;
	NSUInteger _admissionCount;
	NSError *_failureError;
	void (^_cancellationHandler)(void);
}

- (instancetype)initWithHandle:(MADVerifiedResult *)handle
						 entry:(id)entryState
					generation:(NSString *)generation {
	if (self = [super init]) {
		_leaseLock = [[NSRecursiveLock alloc] init];
		_handle = handle;
		_entryState = (MADVerifiedEntryState *)entryState;
		_generation = [generation copy];
		_valid = YES;
	}
	return self;
}

- (NSString *)generation { return _generation; }
- (MADVerifiedEntryState *)verifiedEntryState { return _entryState; }

- (BOOL)isValid {
	[_leaseLock lock];
	BOOL valid = _valid && !_ended && !_invalidated && !_consumerReleased;
	[_leaseLock unlock];
	return valid;
}

- (NSError *)failureError {
	[_leaseLock lock];
	NSError *failure = [_failureError copy];
	[_leaseLock unlock];
	return failure;
}

- (nullable void (^)(void))markInvalidWithError:(NSError *)error {
	[_leaseLock lock];
	if (_ended || _invalidated) {
		[_leaseLock unlock];
		return nil;
	}
	_invalidated = YES;
	_valid = NO;
	_failureError = [error copy];
	void (^handler)(void) = _cancellationHandler;
	_cancellationHandler = nil;
	[_leaseLock unlock];
	return handler;
}

- (void)invalidateWithError:(NSError *)error {
	void (^handler)(void) = [self markInvalidWithError:error];
	if (handler != nil) handler();
}

- (BOOL)revalidateWithFreshContentVerification:(BOOL)fresh
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_leaseLock lock];
	BOOL valid = _valid && !_ended && !_invalidated && !_consumerReleased;
	MADVerifiedResult *handle = _handle;
	NSError *failure = [_failureError copy];
	[_leaseLock unlock];
	if (!valid || handle == nil) {
		if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"lease_invalid",
			@"The verified result lease is no longer valid.", _generation, nil);
		return NO;
	}
	return [handle revalidateLease:self fresh:fresh error:error];
}

- (nullable MADDatabaseConnection *)newReadOnlyConnectionWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_leaseLock lock];
	BOOL valid = _valid && !_ended && !_invalidated && !_consumerReleased;
	MADVerifiedResult *handle = _handle;
	[_leaseLock unlock];
	if (!valid || handle == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"lease_invalid",
			@"The verified result lease is no longer valid.", _generation, nil);
		return nil;
	}
	return [handle newConnectionForLease:self error:error];
}

- (nullable id<MADVerifiedConnectionAdmission>)admitConnectionWithSQLiteFilename:(NSString *)sqliteFilename
																boundDatabaseURL:(NSURL *)boundDatabaseURL
																			error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_leaseLock lock];
	BOOL valid = _valid && !_ended && !_invalidated && !_consumerReleased;
	MADVerifiedResult *handle = _handle;
	[_leaseLock unlock];
	if (!valid || handle == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"lease_invalid",
			@"The verified result lease is no longer valid.", _generation, nil);
		return nil;
	}
	return [handle admitConnectionForLease:self
							 sqliteFilename:sqliteFilename
						   boundDatabaseURL:boundDatabaseURL
									 error:error];
}

- (void)setCancellationHandler:(void (^)(void))handler {
	[_leaseLock lock];
	void (^invokeHandler)(void) = nil;
	if (_invalidated || _ended) {
		_cancellationHandler = nil;
		if (_invalidated && !_ended && handler != nil) invokeHandler = [handler copy];
	} else {
		_cancellationHandler = [handler copy];
	}
	[_leaseLock unlock];
	if (invokeHandler != nil) invokeHandler();
}

- (BOOL)tryReserveAdmission {
	[_leaseLock lock];
	if (!_valid || _invalidated || _ended || _consumerReleased) {
		[_leaseLock unlock];
		return NO;
	}
	_admissionCount += 1;
	[_leaseLock unlock];
	return YES;
}

- (void)releaseAdmissionCount {
	[_leaseLock lock];
	if (_admissionCount > 0) _admissionCount -= 1;
	BOOL shouldEnd = (_admissionCount == 0) && (_consumerReleased || _invalidated);
	[_leaseLock unlock];
	if (shouldEnd) [self endLease];
}

- (void)releaseLease {
	[_leaseLock lock];
	if (_consumerReleased) {
		[_leaseLock unlock];
		return;
	}
	_consumerReleased = YES;
	BOOL shouldEnd = (_admissionCount == 0);
	[_leaseLock unlock];
	if (shouldEnd) [self endLease];
}

- (void)endLease {
	MADVerifiedResult *handle = nil;
	[_leaseLock lock];
	if (_ended) {
		[_leaseLock unlock];
		return;
	}
	_ended = YES;
	_valid = NO;
	_cancellationHandler = nil;
	handle = _handle;
	_handle = nil;
	[_leaseLock unlock];
	if (handle != nil) [handle leaseDidEnd:self];
}
@end

#pragma mark - Connection admission token

@interface MADVerifiedConnectionAdmissionToken : NSObject <MADVerifiedConnectionAdmission> {
	NSLock *_stateLock;
	MADVerifiedResult *_handle;
	MADVerifiedResultLease *_lease;
	NSString *_generation;
	MADVerifiedResultAdapter _adapter;
	NSString *_requestedSQLiteFilename;
	NSString *_sqliteFilename;
	NSURL *_boundDatabaseURL;
	int _duplicateFD;
	BOOL _opened;
	BOOL _opening;
	BOOL _finished;
}
- (instancetype)initWithHandle:(MADVerifiedResult *)handle
						 lease:(MADVerifiedResultLease *)lease
					generation:(NSString *)generation
					   adapter:(MADVerifiedResultAdapter)adapter
	 requestedSQLiteFilename:(NSString *)requestedSQLiteFilename
			 sqliteFilename:(NSString *)sqliteFilename
			   boundDatabaseURL:(NSURL *)boundDatabaseURL
				   duplicateFD:(int)duplicateFD;
@end

@implementation MADVerifiedConnectionAdmissionToken

- (instancetype)initWithHandle:(MADVerifiedResult *)handle
						 lease:(MADVerifiedResultLease *)lease
					generation:(NSString *)generation
					   adapter:(MADVerifiedResultAdapter)adapter
	 requestedSQLiteFilename:(NSString *)requestedSQLiteFilename
			 sqliteFilename:(NSString *)sqliteFilename
			   boundDatabaseURL:(NSURL *)boundDatabaseURL
				   duplicateFD:(int)duplicateFD {
	if (self = [super init]) {
		_stateLock = [[NSLock alloc] init];
		_handle = handle;
		_lease = lease;
		_generation = [generation copy];
		_adapter = adapter;
		_requestedSQLiteFilename = [requestedSQLiteFilename copy];
		_sqliteFilename = [sqliteFilename copy];
		_boundDatabaseURL = [boundDatabaseURL copy];
		_duplicateFD = duplicateFD;
	}
	return self;
}

- (NSString *)sqliteFilename { return _sqliteFilename; }
- (NSURL *)boundDatabaseURL { return _boundDatabaseURL; }

- (BOOL)admissionValidateBeforeOpenWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_stateLock lock];
	if (_finished || _opening) {
		[_stateLock unlock];
		if (error != NULL) {
			*error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"admission_finished",
				@"The verified connection admission is no longer usable.", nil, nil);
		}
		return NO;
	}
	_opening = YES;
	MADVerifiedResult *handle = _handle;
	MADVerifiedResultLease *lease = _lease;
	NSString *filename = _requestedSQLiteFilename;
	NSURL *boundURL = _boundDatabaseURL;
	[_stateLock unlock];
	NSError *validationError = nil;
	BOOL valid = handle != nil && lease != nil &&
		[handle validatePendingAdmissionForLease:lease sqliteFilename:filename boundDatabaseURL:boundURL includePathState:NO error:&validationError];
	[_stateLock lock];
	if (_finished) {
		_opening = NO;
		[_stateLock unlock];
		return NO;
	}
	if (!valid) {
		_finished = YES;
		_opening = NO;
		int duplicateFD = _duplicateFD;
		_duplicateFD = -1;
		_handle = nil;
		_lease = nil;
		[_stateLock unlock];
		if (handle != nil && lease != nil) [handle admissionDidFinishForLease:lease wasOpen:NO];
		if (duplicateFD >= 0) MADVerifiedCloseFD(&duplicateFD);
		if (error != NULL) {
			*error = validationError ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"admission_invalid",
				@"The verified connection admission is no longer valid.", nil, nil);
		}
		return NO;
	}
	_opening = NO;
	[_stateLock unlock];
	return YES;
}

- (BOOL)admissionDidOpen {
	[_stateLock lock];
	if (_finished || _opening) {
		[_stateLock unlock];
		return NO;
	}
	_opening = YES;
	MADVerifiedResult *handle = _handle;
	MADVerifiedResultLease *lease = _lease;
	NSString *filename = _requestedSQLiteFilename;
	NSURL *boundURL = _boundDatabaseURL;
	[_stateLock unlock];
	NSError *validationError = nil;
	BOOL valid = handle != nil && lease != nil &&
		[handle validatePendingAdmissionForLease:lease sqliteFilename:filename boundDatabaseURL:boundURL includePathState:NO error:&validationError];
	[_stateLock lock];
	if (_finished) {
		_opening = NO;
		[_stateLock unlock];
		return NO;
	}
	if (!valid) {
		// SQLite already opened and attached this token as its lifetime tracker;
		// keep the pending admission reserved until that handle is actually
		// destroyed by the caller's close path.
		_opening = NO;
		_opened = NO;
		[_stateLock unlock];
		return NO;
	}
	BOOL accepted = [handle admissionDidOpenForLease:lease];
	if (!accepted) {
		_opening = NO;
		_opened = NO;
		[_stateLock unlock];
		return NO;
	}
	_opened = YES;
	_opening = NO;
	[_stateLock unlock];
	return YES;
}

- (void)finishAdmission {
	[_stateLock lock];
	if (_finished) {
		[_stateLock unlock];
		return;
	}
	_finished = YES;
	BOOL wasOpen = _opened;
	MADVerifiedResult *handle = _handle;
	MADVerifiedResultLease *lease = _lease;
	int duplicateFD = _duplicateFD;
	_duplicateFD = -1;
	_handle = nil;
	_lease = nil;
	[_stateLock unlock];
	if (handle != nil && lease != nil) [handle admissionDidFinishForLease:lease wasOpen:wasOpen];
	if (duplicateFD >= 0) MADVerifiedCloseFD(&duplicateFD);
}

- (void)dealloc {
	[self finishAdmission];
}

- (void)admissionDidFail { [self finishAdmission]; }
- (void)admissionDidDestroy { [self finishAdmission]; }

@end

#pragma mark - Verified table binding

@interface MADVerifiedTableBindingObject : NSObject <MADVerifiedTableBinding>
@property (nonatomic, strong, readonly) MADVerifiedResult *handle;
@property (nonatomic, strong, readonly) MADVerifiedEntryState *entryState;
@property (nonatomic, copy, readonly) NSString *entryGeneration;
@property (nonatomic, copy, readonly) NSURL *rowDatabaseURL;
- (instancetype)initWithHandle:(MADVerifiedResult *)handle
					entryState:(MADVerifiedEntryState *)entryState
			   entryGeneration:(NSString *)generation
				rowDatabaseURL:(NSURL *)rowURL;
@end

@implementation MADVerifiedTableBindingObject
- (instancetype)initWithHandle:(MADVerifiedResult *)handle
					entryState:(MADVerifiedEntryState *)entryState
			   entryGeneration:(NSString *)generation
				rowDatabaseURL:(NSURL *)rowURL {
	if (self = [super init]) {
		_handle = handle;
		_entryState = entryState;
		_entryGeneration = [generation copy];
		_rowDatabaseURL = [rowURL copy];
	}
	return self;
}
- (nullable NSData *)columnMapData {
	MADVerifiedResult *handle = self.handle;
	if (handle == nil) return nil;
	return [handle entryForGeneration:self.entryGeneration].verifiedColumnMapData;
}
- (nullable id<MADVerifiedRowLease>)newLeaseWithFreshContentVerification:(BOOL)fresh
																	error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self.handle leaseForEntryState:self.entryState fresh:fresh error:error];
}
@end

#pragma mark - Handle implementation

@implementation MADVerifiedResult

- (instancetype)init {
	if (self = [super init]) {
		_lock = [[NSRecursiveLock alloc] init];
		_pins = [[NSMutableArray alloc] init];
		_activeLeases = [[NSMutableSet alloc] init];
		_warnings = @[];
		_handleIdentifier = [[NSUUID UUID].UUIDString copy];
		_stateEpoch = 1;
		_selectedOrderedQueryIdentifiers = @[];
	}
	return self;
}

- (void)dealloc {
	[self cleanupResources];
}

- (void)bumpStateEpochLocked {
	_stateEpoch += 1;
}

- (MADVerifiedResultContentState)contentStateForEntryStateLocked:(MADVerifiedEntryState *)state
												selectionCurrent:(BOOL)selectionCurrent {
	if (state == nil) return MADVerifiedResultContentStateUnchecked;
	if (state.invalid || state.structureState == MADVerifiedResultStructureStateInvalid) {
		return MADVerifiedResultContentStateInvalid;
	}
	if (_metadataValidated && selectionCurrent && state.digestVerified &&
		state.structureState == MADVerifiedResultStructureStateValid && state.rowContentVerified) {
		return MADVerifiedResultContentStateVerified;
	}
	return MADVerifiedResultContentStateUnchecked;
}

// Caller holds _lock.
- (MADVerifiedResultEntryObservation *)entryObservationForState:(MADVerifiedEntryState *)state
											   selectionCurrent:(BOOL)selectionCurrent
											metadataValidated:(BOOL)metadataValidated
													 operation:(MADVerifiedResultOperation)operation {
	MADVerifiedResultEntryObservation *entry = [[MADVerifiedResultEntryObservation alloc] init];
	MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
	entry.queryIdentifier = state.queryIdentifier;
	entry.generation = state.generation;
	entry.declaredRowCount = receiptEntry != nil
		? [NSNumber numberWithUnsignedLongLong:receiptEntry.rowCount]
		: nil;
	entry.observedRowCount = state.observedRowCount;
	entry.structureState = state.structureState;
	entry.tableKindVerified = state.tableKindVerified;
	entry.physicalSchemaVerified = state.physicalSchemaVerified;
	entry.rowContentDigestVerified = state.digestVerified;
	BOOL metadataOK = metadataValidated && _metadataValidated;
	BOOL structuralOK = metadataOK && selectionCurrent && !state.invalid &&
		state.structureState == MADVerifiedResultStructureStateValid;
	entry.structurallyAvailable = structuralOK;
	MADVerifiedResultContentState contentState = [self contentStateForEntryStateLocked:state selectionCurrent:selectionCurrent];
	if (!metadataOK && contentState == MADVerifiedResultContentStateVerified) {
		contentState = MADVerifiedResultContentStateUnchecked;
	}
	entry.contentVerificationState = contentState;
	entry.rowConsumptionPermitted = (operation == MADVerifiedResultOperationConsumeRows) &&
		metadataOK && selectionCurrent && structuralOK &&
		contentState == MADVerifiedResultContentStateVerified && !state.invalid;
	return entry;
}

+ (NSString *)descriptorPathPrefix {
#if defined(__APPLE__)
	// Apple's /dev/fd is a descriptor filesystem path that the linked SQLite
	// xFullPathname preserves; xOpen receives /dev/fd/N and opens the retained
	// descriptor object even if the ordinary pathname is replaced.
	struct stat zeroStat;
	if (stat("/dev/fd/0", &zeroStat) == 0) {
		struct stat ownStat;
		if (fstat(0, &ownStat) == 0 && zeroStat.st_dev == ownStat.st_dev && zeroStat.st_ino == ownStat.st_ino) {
			return @"/dev/fd/";
		}
	}
#endif
	// Linux /dev/fd and /proc/self/fd are symlinks to the open file's ordinary
	// pathname; the linked SQLite unix VFS resolves them in xFullPathname before
	// xOpen, so descriptor URIs do not bind the file SQLite reads (confirmed by
	// the test-only forwarding VFS on Linux SQLite 3.53.3).  Fail closed and let
	// automatic mode use the verified private snapshot instead.
	return nil;
}

- (NSString *)descriptorPathPrefixLocked {
	if (_descriptorPathPrefix == nil) {
		NSString *prefix = [MADVerifiedResult descriptorPathPrefix];
		_descriptorPathPrefix = prefix ?: @"";
	}
	return _descriptorPathPrefix.length > 0 ? _descriptorPathPrefix : nil;
}

- (BOOL)isClosed {
	[_lock lock];
	BOOL closed = _closed;
	[_lock unlock];
	return closed;
}

- (BOOL)isInvalidated {
	[_lock lock];
	BOOL invalidated = _invalidated;
	[_lock unlock];
	return invalidated;
}

- (NSString *)publicationId { return _publicationId; }
- (NSString *)generation { return _rootGeneration; }
- (NSString *)publishedAt { return _receipt.publishedAt; }
- (NSString *)executedAt { return _receipt.execution.executedAt; }
- (NSString *)metadataSha256 { return _metadataSha256; }
- (BOOL)metadataValidated { return _metadataValidated; }
- (BOOL)wholePublicationMapsVerified { return _wholePublicationMapsVerified; }
- (NSArray<NSString *> *)warnings { return _warnings; }
- (MADReceiptV3CheckedFacts)checkedFacts { return _checkedFacts; }
- (MADVerifiedResultAdapter)adapterUsed { return _adapterUsed; }
- (NSURL *)snapshotDirectoryURL {
	[_lock lock];
	NSURL *url = _snapshotDirectoryURL;
	[_lock unlock];
	return url;
}

- (MADReceiptV3VerificationState)verificationState {
	[_lock lock];
	MADReceiptV3VerificationState state = _verificationState;
	[_lock unlock];
	return state;
}

- (NSString *)verificationStateToken {
	return MADReceiptV3VerificationStateToken(self.verificationState);
}

- (uint64_t)totalMapBytesVerified {
	[_lock lock];
	uint64_t value = _totalMapBytesVerified;
	[_lock unlock];
	return value;
}

- (uint64_t)totalRowBytesVerified {
	[_lock lock];
	uint64_t value = _totalRowBytesVerified;
	[_lock unlock];
	return value;
}

- (uint64_t)totalSnapshotBytesCopied {
	[_lock lock];
	uint64_t value = _totalSnapshotBytesCopied;
	[_lock unlock];
	return value;
}

- (uint64_t)retainedMapBytes {
	[_lock lock];
	uint64_t value = _reservedMapBytes;
	[_lock unlock];
	return value;
}

- (uint64_t)peakRetainedMapBytes {
	[_lock lock];
	uint64_t value = _peakReservedMapBytes;
	[_lock unlock];
	return value;
}

- (NSUInteger)activeLeaseCount {
	[_lock lock];
	NSUInteger count = _activeLeases.count;
	[_lock unlock];
	return count;
}

- (NSUInteger)leasedConnectionCount {
	[_lock lock];
	NSUInteger count = _openConnectionCount;
	[_lock unlock];
	return count;
}

- (NSUInteger)pendingConnectionCount {
	[_lock lock];
	NSUInteger count = _pendingConnectionCount;
	[_lock unlock];
	return count;
}

- (BOOL)hasActivePins {
	[_lock lock];
	BOOL active = _pins.count > 0;
	[_lock unlock];
	return active;
}

- (NSArray<NSString *> *)rowContentVerifiedEntryGenerations {
	[_lock lock];
	NSMutableArray *generations = [NSMutableArray array];
	for (MADVerifiedEntryState *state in _orderedEntries) {
		if (state.rowContentVerified) [generations addObject:state.generation];
	}
	[_lock unlock];
	return [generations copy];
}

- (MADVerifiedResultEntry *)snapshotForState:(MADVerifiedEntryState *)state {
	MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
	MADVerifiedResultEntry *entry = [[MADVerifiedResultEntry alloc] init];
	BOOL live = !_closed && !_closing && !_invalidated;
	entry.queryIdentifier = state.queryIdentifier;
	entry.generation = state.generation;
	entry.rowFile = receiptEntry.rowFile;
	entry.columnMapFile = receiptEntry.columnMapFile;
	entry.rowCount = receiptEntry.rowCount;
	entry.declaredRowCount = receiptEntry.rowCount;
	entry.observedRowCount = state.observedRowCount;
	entry.structureState = state.structureState;
	entry.structurallyAvailable = live && !state.invalid &&
		state.structureState == MADVerifiedResultStructureStateValid;
	entry.tableKindVerified = state.tableKindVerified;
	entry.physicalSchemaVerified = state.physicalSchemaVerified;
	entry.columns = receiptEntry.columns;
	entry.rowContentVerified = state.rowContentVerified;
	entry.rowContentDigestVerified = state.digestVerified;
	entry.contentVerificationState = [self contentStateForEntryStateLocked:state selectionCurrent:live];
	entry.verifiedColumnMapData = state.mapData;
	entry.observedRowFileSha256 = state.observedRowFileSha256;
	entry.observedRowFileBytes = state.observedRowFileBytes;
	entry.observedColumnMapSha256 = state.observedColumnMapSha256;
	entry.observedColumnMapBytes = state.observedColumnMapBytes;
	return entry;
}

- (MADVerifiedResultEntry *)entryForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier == nil) return nil;
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByQueryIdentifier[queryIdentifier];
	MADVerifiedResultEntry *entry = state != nil ? [self snapshotForState:state] : nil;
	[_lock unlock];
	return entry;
}

- (MADVerifiedResultEntry *)entryForGeneration:(NSString *)generation {
	if (generation == nil) return nil;
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByGeneration[generation];
	MADVerifiedResultEntry *entry = state != nil ? [self snapshotForState:state] : nil;
	[_lock unlock];
	return entry;
}

static NSString *MADVerifiedColumnContractToken(MADReceiptV3Column *column) {
	if (column == nil) return @"";
	return [NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@\x1f%ld",
		column.key ?: @"", column.type ?: @"", column.encoding ?: @"",
		column.hasScale ? @"1" : @"0", column.hasScale ? (long)column.scale : 0L];
}

- (nullable MADVerifiedEntryIdentity *)layoutEntryIdentityForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier.length == 0) return nil;
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByQueryIdentifier[queryIdentifier];
	MADReceiptV3Receipt *receipt = _receipt;
	BOOL live = !_closed && !_closing && !_invalidated && _metadataValidated;
	BOOL verified = live && state != nil && !state.invalid && state.digestVerified &&
		state.structureState == MADVerifiedResultStructureStateValid && state.rowContentVerified;
	NSString *publicationId = [_publicationId copy];
	NSString *metadataSha = [_metadataSha256 copy];
	NSString *generation = [state.generation copy];
	NSString *role = [state.queryIdentifier copy];
	MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
	NSString *observedRowSha = [state.observedRowFileSha256 copy];
	uint64_t observedRowBytes = state.observedRowFileBytes;
	NSString *observedMapSha = [state.observedColumnMapSha256 copy];
	uint64_t observedMapBytes = state.observedColumnMapBytes;
	[_lock unlock];
	if (state == nil || receipt == nil || receiptEntry == nil) return nil;
	NSString *rowSha = observedRowSha ?: receiptEntry.integrity.rowFileSha256;
	uint64_t rowBytes = observedRowSha != nil ? observedRowBytes : receiptEntry.integrity.rowFileBytes;
	NSString *mapSha = observedMapSha ?: receiptEntry.integrity.columnMapSha256;
	uint64_t mapBytes = observedMapSha != nil ? observedMapBytes : receiptEntry.integrity.columnMapBytes;
	NSMutableArray<NSString *> *tokens = [NSMutableArray arrayWithCapacity:receiptEntry.columns.count];
	for (MADReceiptV3Column *column in receiptEntry.columns) {
		[tokens addObject:MADVerifiedColumnContractToken(column)];
	}
	NSArray<NSString *> *capabilities = [receipt.requiredCapabilities sortedArrayUsingSelector:@selector(compare:)] ?: @[];
	MADReceiptV3ParameterIdentity *parameter = receipt.parameter;
	return [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:role
				 generation:generation
			  rowFileSha256:rowSha
			   rowFileBytes:rowBytes
			columnMapSha256:mapSha
			 columnMapBytes:mapBytes
			  publicationId:publicationId
			 metadataSha256:metadataSha
		   rowStorageFormat:receipt.rowStorageFormat
		  rowStorageVersion:receipt.rowStorageVersion
	   requiredCapabilities:capabilities
	 columnContractTokens:tokens
	   parameterDeclarationDigest:parameter.declarationDigest
	parameterValueFingerprintDigest:parameter.valueFingerprint.digest
			 verificationClass:(verified ? MADVerifiedLayoutVerificationClassContentVerified
										 : MADVerifiedLayoutVerificationClassUnbound)];
}

- (NSArray<MADVerifiedResultLease *> *)snapshotLeasesForEntry:(MADVerifiedEntryState *)state {
	[_lock lock];
	NSMutableArray *result = [NSMutableArray array];
	for (MADVerifiedResultLease *lease in _activeLeases) {
		if (state == nil || lease.verifiedEntryState == state) [result addObject:lease];
	}
	[_lock unlock];
	return result;
}

- (void)leaseDidEnd:(MADVerifiedResultLease *)lease {
	[_lock lock];
	[_activeLeases removeObject:lease];
	BOOL shouldCleanup = (_invalidated || _closing) && _activeLeases.count == 0 &&
		_activeVerifications == 0 && _pendingConnectionCount == 0;
	[_lock unlock];
	if (shouldCleanup) [self cleanupResources];
}

- (void)markEntryInvalid:(MADVerifiedEntryState *)state
				   error:(NSError *)error
				 actions:(MADVerifiedPendingActions *)actions {
	if (state == nil) return;
	NSMutableArray<MADVerifiedResultLease *> *leases = [NSMutableArray array];
	NSString *category = error.userInfo[MADVerifiedResultFailureCategoryErrorKey];
	BOOL contentCause = (error.code == MADVerifiedResultErrorContentDigestMismatch) ||
		[category isEqualToString:@"content_digest_mismatch"];
	BOOL notDamage = (error.code == MADVerifiedResultErrorInvalidated) ||
		(error.code == MADVerifiedResultErrorCancelled);
	[_lock lock];
	if (state.invalidError == nil) state.invalidError = [error copy];
	state.invalid = YES;
	state.rowContentVerified = NO;
	if (contentCause) {
		state.digestVerified = NO;
		state.observedRowCount = nil;
		state.tableKindVerified = NO;
		state.physicalSchemaVerified = NO;
	}
	if (!notDamage) {
		state.structureState = MADVerifiedResultStructureStateInvalid;
		if (state.structureError == nil) state.structureError = [error copy];
	}
	_verificationState = MADReceiptV3VerificationStateContentInvalid;
	[self bumpStateEpochLocked];
	for (MADVerifiedResultLease *lease in _activeLeases) {
		if (lease.verifiedEntryState == state) [leases addObject:lease];
	}
	[_lock unlock];
	for (MADVerifiedResultLease *lease in leases) {
		void (^handler)(void) = [lease markInvalidWithError:error];
		if (handler != nil) [actions addBlock:handler];
	}
}

- (void)recordStructureFailureForState:(MADVerifiedEntryState *)state
								 error:(NSError *)classifiedError
								 class:(MADVerifiedFailureClass)failureClass {
	if (state == nil || classifiedError == nil) return;
	[_lock lock];
	if (state.invalid) {
		// Terminal entry damage (and its preserved observed facts/error) cannot
		// be overwritten by a later concurrent success or unavailability.
		[_lock unlock];
		return;
	}
	switch (failureClass) {
		case MADVerifiedFailureClassConfirmedDamage:
			state.tableKindVerified = NO;
			state.physicalSchemaVerified = NO;
			if (state.structureError == nil) state.structureError = [classifiedError copy];
			state.structureState = MADVerifiedResultStructureStateInvalid;
			[self bumpStateEpochLocked];
			[_lock unlock];
			{
				MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
				[self markEntryInvalid:state error:classifiedError actions:actions];
				MADVerifiedActionScopeEnd(actions);
			}
			return;
		case MADVerifiedFailureClassUnavailable:
			state.structureState = MADVerifiedResultStructureStateUnavailable;
			state.observedRowCount = nil;
			state.tableKindVerified = NO;
			state.physicalSchemaVerified = NO;
			state.structureError = [classifiedError copy];
			[self bumpStateEpochLocked];
			[_lock unlock];
			return;
		case MADVerifiedFailureClassCancelled:
		case MADVerifiedFailureClassInvalidated:
			if (state.structureState != MADVerifiedResultStructureStateValid) {
				state.structureState = MADVerifiedResultStructureStateUnavailable;
				state.observedRowCount = nil;
				state.tableKindVerified = NO;
				state.physicalSchemaVerified = NO;
			}
			state.structureError = [classifiedError copy];
			[self bumpStateEpochLocked];
			[_lock unlock];
			return;
		case MADVerifiedFailureClassNone:
		default:
			[_lock unlock];
			return;
	}
}

- (void)markStateStructureUnavailable:(MADVerifiedEntryState *)state error:(NSError *)error {
	[self recordStructureFailureForState:state error:error class:MADVerifiedFailureClassUnavailable];
}

- (void)recordStructuralObservation:(MADDataTableStructuralObservation *)tableObservation
						  forState:(MADVerifiedEntryState *)state
							 error:(NSError *)classifiedError
							  class:(MADVerifiedFailureClass)failureClass {
	if (state == nil) return;
	if (failureClass == MADVerifiedFailureClassNone && tableObservation != nil &&
		tableObservation.structurallyConsistent) {
		[_lock lock];
		if (state.invalid) {
			[_lock unlock];
			return;
		}
		BOOL changed = state.structureState != MADVerifiedResultStructureStateValid ||
			state.observedRowCount == nil ||
			![state.observedRowCount isEqualToNumber:tableObservation.observedRowCount] ||
			!state.tableKindVerified || !state.physicalSchemaVerified;
		state.structureState = MADVerifiedResultStructureStateValid;
		state.observedRowCount = tableObservation.observedRowCount;
		state.tableKindVerified = tableObservation.tableSchemaVerified;
		state.physicalSchemaVerified = tableObservation.tableSchemaVerified;
		state.structureError = nil;
		if (changed) [self bumpStateEpochLocked];
		[_lock unlock];
		return;
	}
	// Structural failure: keep the observed count when the SQLite count was
	// actually observed (for example a count mismatch), otherwise report unknown.
	[_lock lock];
	if (state.invalid) {
		[_lock unlock];
		return;
	}
	if (tableObservation != nil) {
		state.observedRowCount = tableObservation.observedRowCount;
	} else {
		state.observedRowCount = nil;
	}
	if (failureClass != MADVerifiedFailureClassConfirmedDamage &&
		(tableObservation == nil || tableObservation.observedRowCount == nil)) {
		state.observedRowCount = nil;
	}
	state.tableKindVerified = NO;
	state.physicalSchemaVerified = NO;
	[_lock unlock];
	[self recordStructureFailureForState:state error:classifiedError class:failureClass];
}

- (void)markAllLeasesInvalidWithError:(NSError *)error
							  actions:(MADVerifiedPendingActions *)actions {
	[_lock lock];
	NSArray<MADVerifiedResultLease *> *leases = [_activeLeases allObjects];
	[_lock unlock];
	for (MADVerifiedResultLease *lease in leases) {
		void (^handler)(void) = [lease markInvalidWithError:error];
		if (handler != nil) [actions addBlock:handler];
	}
}

- (void)markHandleCancelledWithError:(NSError *)error
							 actions:(MADVerifiedPendingActions *)actions {
	NSMutableArray<MADVerifiedResultLease *> *leases = [NSMutableArray array];
	[_lock lock];
	if (_invalidated || _closed) {
		[_lock unlock];
		return;
	}
	_invalidated = YES;
	_failureError = [error copy];
	_verificationState = MADReceiptV3VerificationStateCancelled;
	[self bumpStateEpochLocked];
	for (MADVerifiedResultLease *lease in _activeLeases) [leases addObject:lease];
	[_lock unlock];
	for (MADVerifiedResultLease *lease in leases) {
		void (^handler)(void) = [lease markInvalidWithError:error];
		if (handler != nil) [actions addBlock:handler];
	}
	__weak MADVerifiedResult *weakSelf = self;
	[actions addBlock:^{
		MADVerifiedResult *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		[strongSelf->_lock lock];
		BOOL shouldCleanup = (strongSelf->_invalidated || strongSelf->_closing) &&
			strongSelf->_activeLeases.count == 0 && strongSelf->_activeVerifications == 0 &&
			strongSelf->_pendingConnectionCount == 0;
		[strongSelf->_lock unlock];
		if (shouldCleanup) [strongSelf cleanupResources];
	}];
}

- (void)invalidateEntry:(MADVerifiedEntryState *)state error:(NSError *)error {
	MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
	[self markEntryInvalid:state error:error actions:actions];
	MADVerifiedActionScopeEnd(actions);
}

- (void)invalidateAllLeasesWithError:(NSError *)error {
	MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
	[self markAllLeasesInvalidWithError:error actions:actions];
	MADVerifiedActionScopeEnd(actions);
}

- (BOOL)reserveMapBytes:(uint64_t)bytes error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	uint64_t maximum = MADVerifiedMaximumRetainedMapBytesValue();
	[_lock lock];
	BOOL ok = (bytes <= maximum) && (_reservedMapBytes <= maximum - bytes);
	if (ok) {
		_reservedMapBytes += bytes;
		if (_reservedMapBytes > _peakReservedMapBytes) _peakReservedMapBytes = _reservedMapBytes;
	}
	[_lock unlock];
	if (!ok) {
		if (error != NULL) {
			*error = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"retained_map_bytes_exceeded",
				@"The publication's retained maps exceed this build's memory limit.", nil, nil);
		}
		return NO;
	}
	return YES;
}

- (void)releaseMapBytes:(uint64_t)bytes {
	[_lock lock];
	if (bytes >= _reservedMapBytes) _reservedMapBytes = 0;
	else _reservedMapBytes -= bytes;
	[_lock unlock];
}

- (BOOL)revalidateEntryStateLocked:(MADVerifiedEntryState *)state
							 fresh:(BOOL)fresh
					  actionsSlot:(MADVerifiedPendingActions * __strong *)actionsSlot
		   operationCancellation:(nullable BOOL (^)(void))operationCancellation
							 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_lock lock];
	BOOL handleClosed = _closed || _closing || _invalidated;
	NSError *handleFailure = [_failureError copy];
	BOOL (^cancellation)(void) = _cancellation;
	BOOL entryInvalid = state.invalid;
	NSError *entryFailure = [state.invalidError copy];
	BOOL verified = state.rowContentVerified;
	int rowFD = state.rowFD;
	int snapshotFD = state.snapshotFD;
	MADVerifiedFileIdentity rowIdentity = state.rowIdentity;
	MADVerifiedFileIdentity snapshotIdentity = state.snapshotIdentity;
	MADVerifiedResultAdapter adapter = state.rowAdapter;
	[_lock unlock];
	if (handleClosed) {
		if (error != NULL) *error = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", state.generation, nil);
		return NO;
	}
	if (MADVerifiedCancellationRequested(cancellation)) {
		NSError *cancelled = MADVerifiedCancelledError();
		[self markHandleCancelledWithError:cancelled actions:MADVerifiedEnsureActionScope(actionsSlot)];
		if (error != NULL) *error = cancelled;
		return NO;
	}
	if (MADVerifiedCancellationRequested(operationCancellation)) {
		if (error != NULL) *error = MADVerifiedCancelledError();
		return NO;
	}
	if (entryInvalid) {
		if (error != NULL) *error = entryFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
			@"The verified result entry is no longer valid.", state.generation, nil);
		return NO;
	}
	if (!verified) {
		NSError *notVerified = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_row_not_verified",
			@"The result entry's row content has not been verified.", state.generation, nil);
		if (error != NULL) *error = notVerified;
		return NO;
	}
	int fd = (adapter == MADVerifiedResultAdapterDescriptorPath) ? rowFD : snapshotFD;
	MADVerifiedFileIdentity expected = (adapter == MADVerifiedResultAdapterDescriptorPath) ? rowIdentity : snapshotIdentity;
	if (fd < 0) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_descriptor_closed",
			@"The verified result descriptor is no longer open.", state.generation, nil);
		return NO;
	}
	MADVerifiedFileIdentity current = MADVerifiedIdentityFromFD(fd);
	if (!MADVerifiedFileIdentityEqual(&expected, &current)) {
		NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_identity_changed",
			@"The verified row database changed after verification.", state.generation, nil);
		[self markEntryInvalid:state error:changed actions:MADVerifiedEnsureActionScope(actionsSlot)];
		if (error != NULL) *error = changed;
		return NO;
	}
	if (fresh) {
		if (![self validatePathStateLockedForEntryState:state actionsSlot:actionsSlot error:error]) return NO;
		MADVerifiedRunInterlock(@"row_rehash_before_hash");
		BOOL (^effectiveCancellation)(void) = cancellation;
		if (operationCancellation != NULL) {
			effectiveCancellation = ^BOOL{
				return MADVerifiedCancellationRequested(cancellation) ||
					MADVerifiedCancellationRequested(operationCancellation);
			};
		}
		NSError *hashError = nil;
		if (!MADVerifiedHashDescriptor(fd, state.receiptEntry.integrity.rowFileBytes,
									   state.receiptEntry.integrity.rowFileSha256, effectiveCancellation, NULL, &hashError)) {
			MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
			BOOL cancelledCause = MADVerifiedErrorIsCancellation(hashError);
			if (hashError == nil) {
				hashError = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"row_file_hash_failed",
					@"The verified row database could not be hashed to the recorded length.", state.generation, nil);
			}
			if (!MADVerifiedFileIdentityEqual(&expected, &after) && !cancelledCause) {
				hashError = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
					@"The verified row database changed during verification.", state.generation, hashError);
			}
			if (cancelledCause) {
				if (MADVerifiedCancellationRequested(cancellation)) {
					[self markHandleCancelledWithError:hashError actions:MADVerifiedEnsureActionScope(actionsSlot)];
				}
			} else if (MADVerifiedErrorHasResourceCause(hashError)) {
				// I/O or resource failure during a fresh hash is not corruption.
			} else {
				[self markEntryInvalid:state error:hashError actions:MADVerifiedEnsureActionScope(actionsSlot)];
			}
			if (error != NULL) *error = hashError;
			return NO;
		}
		MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
		if (!MADVerifiedFileIdentityEqual(&expected, &after)) {
			NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
				@"The verified row database changed during verification.", state.generation, nil);
			[self markEntryInvalid:state error:changed actions:MADVerifiedEnsureActionScope(actionsSlot)];
			if (error != NULL) *error = changed;
			return NO;
		}
		[_lock lock];
		_totalRowBytesVerified += state.receiptEntry.integrity.rowFileBytes;
		MADVerifiedRecordVerifiedRowBytes(state.receiptEntry.integrity.rowFileBytes);
		[_lock unlock];
	}
	return YES;
}

- (BOOL)revalidateEntryState:(MADVerifiedEntryState *)state
					   fresh:(BOOL)fresh
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self revalidateEntryState:state fresh:fresh operationCancellation:nil error:error];
}

- (BOOL)revalidateEntryState:(MADVerifiedEntryState *)state
					   fresh:(BOOL)fresh
		   operationCancellation:(nullable BOOL (^)(void))operationCancellation
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return NO;
	}
	MADVerifiedPendingActions *actions = nil;
	BOOL result = NO;
	[state.verificationLock lock];
	@try {
		result = [self revalidateEntryStateLocked:state fresh:fresh actionsSlot:&actions
							 operationCancellation:operationCancellation error:error];
	} @finally {
		[state.verificationLock unlock];
	}
	if (actions != nil) MADVerifiedActionScopeEnd(actions);
	return result;
}

- (BOOL)validatePathStateLockedForEntryState:(MADVerifiedEntryState *)state
								 actionsSlot:(MADVerifiedPendingActions * __strong *)actionsSlot
									   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_lock lock];
	BOOL handleBad = _closed || _closing || _invalidated;
	BOOL entryInvalid = state.invalid;
	NSError *failure = [state.invalidError copy];
	MADVerifiedResultAdapter adapter = state.rowAdapter;
	NSURL *rowURL = state.rowURL;
	MADVerifiedFileIdentity rowIdentity = state.rowIdentity;
	NSURL *snapshotURL = state.snapshotURL;
	MADVerifiedFileIdentity snapshotIdentity = state.snapshotIdentity;
	[_lock unlock];
	if (handleBad) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", state.generation, nil);
		return NO;
	}
	if (entryInvalid) {
		if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
			@"The verified result entry is no longer valid.", state.generation, nil);
		return NO;
	}
	if (adapter == MADVerifiedResultAdapterDescriptorPath) {
#if !defined(_WIN32)
		struct stat pathStat;
		if (stat(rowURL.path.fileSystemRepresentation, &pathStat) == 0 &&
			(uint64_t)pathStat.st_dev == rowIdentity.dev && (uint64_t)pathStat.st_ino == rowIdentity.ino) {
			NSError *sidecarError = nil;
			if (!MADVerifiedCheckNoSidecars(rowURL.path, @"row_file", state.generation, &sidecarError)) {
				[self markEntryInvalid:state error:sidecarError actions:MADVerifiedEnsureActionScope(actionsSlot)];
				if (error != NULL) *error = sidecarError;
				return NO;
			}
		}
#endif
	} else if (snapshotURL != nil) {
		NSError *storageError = nil;
		if (![MADPrivateStorage validateManagedFileAtURL:snapshotURL error:&storageError]) {
			NSError *snapshotFailure = MADVerifiedErrorForStorage(storageError, @"snapshot_unavailable",
				@"The verified snapshot is no longer available.");
			if (!MADVerifiedErrorHasResourceCause(snapshotFailure)) {
				[self markEntryInvalid:state error:snapshotFailure actions:MADVerifiedEnsureActionScope(actionsSlot)];
			}
			if (error != NULL) *error = snapshotFailure;
			return NO;
		}
		MADVerifiedFileIdentity pathIdentity = MADVerifiedIdentityFromPath(snapshotURL.path);
		if (!MADVerifiedFileIdentityEqual(&snapshotIdentity, &pathIdentity)) {
			NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_path_changed",
				@"The verified snapshot changed after verification.", state.generation, nil);
			[self markEntryInvalid:state error:changed actions:MADVerifiedEnsureActionScope(actionsSlot)];
			if (error != NULL) *error = changed;
			return NO;
		}
	}
	return YES;
}

- (BOOL)validatePathStateForEntryState:(MADVerifiedEntryState *)state
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return NO;
	}
	MADVerifiedPendingActions *actions = nil;
	BOOL result = NO;
	[state.verificationLock lock];
	@try {
		result = [self validatePathStateLockedForEntryState:state actionsSlot:&actions error:error];
	} @finally {
		[state.verificationLock unlock];
	}
	if (actions != nil) MADVerifiedActionScopeEnd(actions);
	return result;
}

- (BOOL)revalidateEntryForQueryIdentifier:(NSString *)queryIdentifier
									fresh:(BOOL)fresh
									error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (queryIdentifier == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"missing_query_identifier",
			@"A query identifier is required.", nil, nil);
		return NO;
	}
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByQueryIdentifier[queryIdentifier];
	[_lock unlock];
	return [self revalidateEntryState:state fresh:fresh error:error];
}

- (BOOL)revalidateLease:(MADVerifiedResultLease *)lease
				  fresh:(BOOL)fresh
				  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADVerifiedEntryState *state = lease.verifiedEntryState;
	return [self revalidateEntryState:state fresh:fresh error:error];
}

- (MADDatabaseConnection *)newConnectionForLease:(MADVerifiedResultLease *)lease
											   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADVerifiedEntryState *state = lease.verifiedEntryState;
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return nil;
	}
	[state.verificationLock lock];
	[_lock lock];
	BOOL usable = !_closed && !_closing && !_invalidated && !state.invalid &&
		state.rowContentVerified && state.mapData != nil &&
		state.sqliteFilename.length > 0 && state.boundDatabaseURL != nil;
	NSString *sqliteFilename = [state.sqliteFilename copy];
	NSURL *boundURL = state.boundDatabaseURL;
	NSString *generation = state.generation;
	[_lock unlock];
	[state.verificationLock unlock];
	if (!usable) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_refused",
			@"The verified result cannot supply a connection.", generation, nil);
		return nil;
	}
	return [[MADDatabaseConnectionSqlite3 alloc] initWithVerifiedSQLiteFilename:sqliteFilename
															   boundDatabaseURL:boundURL
																  verifiedLease:lease];
}

- (nullable id<MADVerifiedConnectionAdmission>)admitConnectionForLease:(MADVerifiedResultLease *)lease
													   sqliteFilename:(NSString *)sqliteFilename
													 boundDatabaseURL:(NSURL *)boundDatabaseURL
																 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADVerifiedEntryState *state = lease.verifiedEntryState;
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return nil;
	}
	MADVerifiedPendingActions *actions = nil;
	id<MADVerifiedConnectionAdmission> token = nil;
	[state.verificationLock lock];
	@try {
		[_lock lock];
		BOOL handleBad = _closed || _closing || _invalidated;
		NSError *handleFailure = [_failureError copy];
		BOOL (^cancellation)(void) = _cancellation;
		BOOL entryBad = state.invalid || !state.rowContentVerified;
		NSError *entryFailure = [state.invalidError copy];
		NSString *currentFilename = [state.sqliteFilename copy];
		NSURL *currentURL = state.boundDatabaseURL;
		MADVerifiedResultAdapter adapter = state.rowAdapter;
		MADVerifiedFileIdentity rowIdentity = state.rowIdentity;
		MADVerifiedFileIdentity snapshotIdentity = state.snapshotIdentity;
		int rowFD = state.rowFD;
		int snapshotFD = state.snapshotFD;
		NSURL *snapshotURL = state.snapshotURL;
		NSURL *rowURL = state.rowURL;
		NSData *mapData = state.mapData;
		MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
		NSString *descriptorPrefix = [self descriptorPathPrefixLocked];
		[_lock unlock];
		if (handleBad) {
			if (error != NULL) *error = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
			return nil;
		}
		if (entryBad) {
			if (error != NULL) *error = entryFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
				@"The verified result entry is no longer valid.", state.generation, nil);
			return nil;
		}
		if (currentFilename.length == 0 || currentURL == nil || mapData == nil ||
			![sqliteFilename isEqualToString:currentFilename] || ![boundDatabaseURL isEqual:currentURL]) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_configuration_stale",
				@"The verified result connection configuration is stale or substituted.", state.generation, nil);
			return nil;
		}
		if ((uint64_t)mapData.length != receiptEntry.integrity.columnMapBytes ||
			state.observedColumnMapSha256 == nil ||
			![state.observedColumnMapSha256 isEqualToString:receiptEntry.integrity.columnMapSha256]) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_binding_mismatch",
				@"The verified connection does not match the entry's retained map.", state.generation, nil);
			return nil;
		}
		if (MADVerifiedCancellationRequested(cancellation)) {
			NSError *cancelled = MADVerifiedCancelledError();
			[self markHandleCancelledWithError:cancelled actions:MADVerifiedEnsureActionScope(&actions)];
			if (error != NULL) *error = cancelled;
			return nil;
		}
		MADVerifiedFileIdentity expected = (adapter == MADVerifiedResultAdapterDescriptorPath) ? rowIdentity : snapshotIdentity;
		int fd = (adapter == MADVerifiedResultAdapterDescriptorPath) ? rowFD : snapshotFD;
		if (adapter != MADVerifiedResultAdapterDescriptorPath && adapter != MADVerifiedResultAdapterPrivateSnapshot) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_configuration_stale",
				@"The verified result connection configuration is stale or substituted.", state.generation, nil);
			return nil;
		}
		MADVerifiedFileIdentity currentIdentity;
		memset(&currentIdentity, 0, sizeof(currentIdentity));
		if (fd >= 0) currentIdentity = MADVerifiedIdentityFromFD(fd);
		if (fd < 0 || !MADVerifiedFileIdentityEqual(&expected, &currentIdentity)) {
			NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"connection_identity_changed",
				@"The verified row database changed after verification.", state.generation, nil);
			[self markEntryInvalid:state error:changed actions:MADVerifiedEnsureActionScope(&actions)];
			if (error != NULL) *error = changed;
			return nil;
		}
		if (adapter == MADVerifiedResultAdapterDescriptorPath) {
#if !defined(_WIN32)
			struct stat pathStat;
			if (rowURL != nil && stat(rowURL.path.fileSystemRepresentation, &pathStat) == 0 &&
				(uint64_t)pathStat.st_dev == rowIdentity.dev && (uint64_t)pathStat.st_ino == rowIdentity.ino) {
				NSError *sidecarError = nil;
				if (!MADVerifiedCheckNoSidecars(rowURL.path, @"row_file", state.generation, &sidecarError)) {
					[self markEntryInvalid:state error:sidecarError actions:MADVerifiedEnsureActionScope(&actions)];
					if (error != NULL) *error = sidecarError;
					return nil;
				}
			}
#endif
		} else {
			NSError *storageError = nil;
			if (snapshotURL == nil || ![MADPrivateStorage validateManagedFileAtURL:snapshotURL error:&storageError]) {
				NSError *snapshotFailure = MADVerifiedErrorForStorage(storageError, @"snapshot_unavailable",
					@"The verified snapshot is no longer available.");
				if (!MADVerifiedErrorHasResourceCause(snapshotFailure)) {
					[self markEntryInvalid:state error:snapshotFailure actions:MADVerifiedEnsureActionScope(&actions)];
				}
				if (error != NULL) *error = snapshotFailure;
				return nil;
			}
			MADVerifiedFileIdentity pathIdentity = MADVerifiedIdentityFromPath(snapshotURL.path);
			if (!MADVerifiedFileIdentityEqual(&snapshotIdentity, &pathIdentity)) {
				NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_path_changed",
					@"The verified snapshot changed after verification.", state.generation, nil);
				[self markEntryInvalid:state error:changed actions:MADVerifiedEnsureActionScope(&actions)];
				if (error != NULL) *error = changed;
				return nil;
			}
			// The finalized snapshot was fully hashed and length-checked against the
			// receipt when it was accepted.  Subsequent admissions verify the retained
			// descriptor and snapshot path identity and revalidate owner-private
			// storage.  Where descriptor paths bind (Apple /dev/fd), SQLite opens the
			// snapshot by descriptor; on Linux the owner-private snapshot path is
			// opened directly because descriptor URIs resolve to ordinary pathnames;
			// on Windows the read-only share-denying handle prevents modification or
			// replacement.  Identity checks below are cheap metadata/size checks; no
			// whole-file hash or pathname scan is repeated per connection.
			MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(snapshotFD);
			MADVerifiedFileIdentity afterPath = MADVerifiedIdentityFromPath(snapshotURL.path);
			if (!MADVerifiedFileIdentityEqual(&snapshotIdentity, &after) ||
				!MADVerifiedFileIdentityEqual(&snapshotIdentity, &afterPath)) {
				NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_changed_after_verification",
					@"The verified snapshot changed after verification.", state.generation, nil);
				[self markEntryInvalid:state error:changed actions:MADVerifiedEnsureActionScope(&actions)];
				if (error != NULL) *error = changed;
				return nil;
			}
		}
		int duplicateFD = -1;
		NSString *authoritativeFilename = currentFilename;
		if (adapter == MADVerifiedResultAdapterDescriptorPath) {
#if defined(_WIN32)
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorAdapterUnavailable, @"unsupported_publication", @"descriptor_path_unavailable",
				@"Descriptor-bound verified connections are not available on this platform.", state.generation, nil);
			return nil;
#else
			// Every connection gets its own descriptor number so concurrent
			// pathname stat/open operations in SQLite and integrity checks never
			// target the same /dev/fd/N node (macOS races on shared /dev/fd paths).
			duplicateFD = MADVerifiedDuplicateDescriptor(rowFD);
			MADVerifiedFileIdentity duplicateIdentity;
			memset(&duplicateIdentity, 0, sizeof(duplicateIdentity));
			if (duplicateFD >= 0) duplicateIdentity = MADVerifiedIdentityFromFD(duplicateFD);
			if (duplicateFD < 0 || !MADVerifiedFileIdentityEqual(&rowIdentity, &duplicateIdentity)) {
				if (duplicateFD >= 0) MADVerifiedCloseFD(&duplicateFD);
				if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"descriptor_duplicate_failed",
					@"The verified row descriptor could not be duplicated for the connection.", state.generation, nil);
				return nil;
			}
			authoritativeFilename = [NSString stringWithFormat:@"file:%@%d?mode=ro&immutable=1", descriptorPrefix ?: @"", duplicateFD];
#endif
		}
		[_lock lock];
		BOOL stillLive = !_closed && !_closing && !_invalidated && !state.invalid &&
			state.rowContentVerified && [currentFilename isEqualToString:state.sqliteFilename] &&
			[currentURL isEqual:state.boundDatabaseURL];
		if (!stillLive) {
			[_lock unlock];
			if (duplicateFD >= 0) MADVerifiedCloseFD(&duplicateFD);
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_refused",
				@"The verified result cannot supply a connection.", state.generation, nil);
			return nil;
		}
		if (![lease tryReserveAdmission]) {
			[_lock unlock];
			if (duplicateFD >= 0) MADVerifiedCloseFD(&duplicateFD);
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"lease_invalid",
				@"The verified result lease is no longer valid.", state.generation, nil);
			return nil;
		}
		_pendingConnectionCount += 1;
		MADVerifiedConnectionAdmissionToken *admission =
			[[MADVerifiedConnectionAdmissionToken alloc] initWithHandle:self
																 lease:lease
															generation:state.generation
															   adapter:adapter
											 requestedSQLiteFilename:currentFilename
													 sqliteFilename:authoritativeFilename
												   boundDatabaseURL:currentURL
														   duplicateFD:duplicateFD];
		if (admission == nil) {
			if (_pendingConnectionCount > 0) _pendingConnectionCount -= 1;
			[_lock unlock];
			if (duplicateFD >= 0) MADVerifiedCloseFD(&duplicateFD);
			[lease releaseAdmissionCount];
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"admission_alloc_failed",
				@"The verified result admission could not be allocated.", state.generation, nil);
			return nil;
		}
		token = admission;
		[_lock unlock];
	} @finally {
		[state.verificationLock unlock];
		if (actions != nil) MADVerifiedActionScopeEnd(actions);
	}
	return token;
}

- (BOOL)validatePendingAdmissionForLease:(MADVerifiedResultLease *)lease
						   sqliteFilename:(NSString *)sqliteFilename
						 boundDatabaseURL:(NSURL *)boundDatabaseURL
						  includePathState:(BOOL)includePathState
									  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADVerifiedEntryState *state = lease.verifiedEntryState;
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return NO;
	}
	MADVerifiedPendingActions *actions = nil;
	BOOL valid = NO;
	[state.verificationLock lock];
	@try {
		[_lock lock];
		if (_closed || _closing || _invalidated) {
			NSError *failure = [_failureError copy];
			[_lock unlock];
			if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
			return NO;
		}
		if (![lease isValid]) {
			NSError *failure = [lease failureError];
			[_lock unlock];
			if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"lease_invalid",
				@"The verified result lease is no longer valid.", state.generation, nil);
			return NO;
		}
		if (state.invalid || !state.rowContentVerified) {
			NSError *failure = [state.invalidError copy];
			[_lock unlock];
			if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
				@"The verified result entry is no longer valid.", state.generation, nil);
			return NO;
		}
		NSString *currentFilename = state.sqliteFilename;
		NSURL *currentURL = state.boundDatabaseURL;
		NSData *mapData = state.mapData;
		MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
		if (currentFilename.length == 0 || currentURL == nil || mapData == nil ||
			![sqliteFilename isEqualToString:currentFilename] || ![boundDatabaseURL isEqual:currentURL]) {
			[_lock unlock];
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_configuration_stale",
				@"The verified result connection configuration is stale or substituted.", state.generation, nil);
			return NO;
		}
		if ((uint64_t)mapData.length != receiptEntry.integrity.columnMapBytes ||
			state.observedColumnMapSha256 == nil ||
			![state.observedColumnMapSha256 isEqualToString:receiptEntry.integrity.columnMapSha256]) {
			[_lock unlock];
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"map_binding_mismatch",
				@"The verified connection does not match the entry's retained map.", state.generation, nil);
			return NO;
		}
		MADVerifiedResultAdapter adapter = state.rowAdapter;
		if (adapter != MADVerifiedResultAdapterDescriptorPath &&
			adapter != MADVerifiedResultAdapterPrivateSnapshot) {
			[_lock unlock];
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_configuration_stale",
				@"The verified result connection configuration is stale or substituted.", state.generation, nil);
			return NO;
		}
		MADVerifiedFileIdentity expected = (adapter == MADVerifiedResultAdapterDescriptorPath) ? state.rowIdentity : state.snapshotIdentity;
		int fd = (adapter == MADVerifiedResultAdapterDescriptorPath) ? state.rowFD : state.snapshotFD;
		BOOL (^cancellation)(void) = _cancellation;
		[_lock unlock];
		if (MADVerifiedCancellationRequested(cancellation)) {
			NSError *cancelled = MADVerifiedCancelledError();
			[self markHandleCancelledWithError:cancelled actions:MADVerifiedEnsureActionScope(&actions)];
			if (error != NULL) *error = cancelled;
			return NO;
		}
		MADVerifiedFileIdentity currentIdentity;
		memset(&currentIdentity, 0, sizeof(currentIdentity));
		if (fd >= 0) currentIdentity = MADVerifiedIdentityFromFD(fd);
		if (fd < 0 || !MADVerifiedFileIdentityEqual(&expected, &currentIdentity)) {
			NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"connection_identity_changed",
				@"The verified row database changed after verification.", state.generation, nil);
			[self markEntryInvalid:state error:changed actions:MADVerifiedEnsureActionScope(&actions)];
			if (error != NULL) *error = changed;
			return NO;
		}
		if (includePathState) {
			if (adapter == MADVerifiedResultAdapterPrivateSnapshot) {
				NSURL *snapshotURL = state.snapshotURL;
				MADVerifiedFileIdentity snapshotIdentity = state.snapshotIdentity;
				NSError *storageError = nil;
				MADVerifiedFileIdentity pathIdentity;
				memset(&pathIdentity, 0, sizeof(pathIdentity));
				if (snapshotURL != nil) pathIdentity = MADVerifiedIdentityFromPath(snapshotURL.path);
				BOOL storageOK = snapshotURL != nil && [MADPrivateStorage validateManagedFileAtURL:snapshotURL error:&storageError];
				BOOL pathMatches = snapshotURL != nil && MADVerifiedFileIdentityEqual(&snapshotIdentity, &pathIdentity);
				if (!storageOK || !pathMatches) {
					NSError *failure = nil;
					if (!pathMatches) {
						failure = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_path_changed",
							@"The verified snapshot changed after verification.", state.generation, storageError);
					} else {
						failure = MADVerifiedErrorForStorage(storageError, @"snapshot_unavailable",
							@"The verified snapshot is no longer available.");
					}
					if (!MADVerifiedErrorHasResourceCause(failure)) {
						[self markEntryInvalid:state error:failure actions:MADVerifiedEnsureActionScope(&actions)];
					}
					if (error != NULL) *error = failure;
					return NO;
				}
			} else {
#if !defined(_WIN32)
				NSURL *rowURL = state.rowURL;
				struct stat pathStat;
				if (rowURL != nil && stat(rowURL.path.fileSystemRepresentation, &pathStat) == 0 &&
					(uint64_t)pathStat.st_dev == expected.dev && (uint64_t)pathStat.st_ino == expected.ino) {
					NSError *sidecarError = nil;
					if (!MADVerifiedCheckNoSidecars(rowURL.path, @"row_file", state.generation, &sidecarError)) {
						[self markEntryInvalid:state error:sidecarError actions:MADVerifiedEnsureActionScope(&actions)];
						if (error != NULL) *error = sidecarError;
						return NO;
					}
				}
#endif
			}
		}
		[_lock lock];
		BOOL stillValid = !_closed && !_closing && !_invalidated && !state.invalid &&
			state.rowContentVerified && [lease isValid] &&
			[currentFilename isEqualToString:state.sqliteFilename] &&
			[currentURL isEqual:state.boundDatabaseURL];
		[_lock unlock];
		if (!stillValid) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"connection_refused",
				@"The verified result cannot supply a connection.", state.generation, nil);
			return NO;
		}
		valid = YES;
	} @finally {
		[state.verificationLock unlock];
		if (actions != nil) MADVerifiedActionScopeEnd(actions);
	}
	return valid;
}

- (BOOL)admissionDidOpenForLease:(MADVerifiedResultLease *)lease {
	[_lock lock];
	BOOL live = !_closed && !_closing && !_invalidated;
	BOOL leaseValid = live ? [lease isValid] : NO;
	if (!leaseValid) {
		[_lock unlock];
		return NO;
	}
	if (_pendingConnectionCount > 0) _pendingConnectionCount -= 1;
	_openConnectionCount += 1;
	[_lock unlock];
	return YES;
}

- (void)admissionDidFinishForLease:(MADVerifiedResultLease *)lease wasOpen:(BOOL)wasOpen {
	[_lock lock];
	if (wasOpen) {
		if (_openConnectionCount > 0) _openConnectionCount -= 1;
	} else {
		if (_pendingConnectionCount > 0) _pendingConnectionCount -= 1;
	}
	[_lock unlock];
	[lease releaseAdmissionCount];
	[_lock lock];
	BOOL shouldCleanup = (_invalidated || _closing) && _activeLeases.count == 0 &&
		_activeVerifications == 0 && _pendingConnectionCount == 0;
	[_lock unlock];
	if (shouldCleanup) [self cleanupResources];
}

- (MADVerifiedResultLease *)leaseForEntryState:(MADVerifiedEntryState *)state
										 fresh:(BOOL)fresh
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return nil;
	}
	[_lock lock];
	BOOL usable = !_closed && !_closing && !_invalidated;
	NSError *failure = [_failureError copy];
	[_lock unlock];
	if (!usable) {
		if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", state.generation, nil);
		return nil;
	}
	if (!state.rowContentVerified || fresh) {
		if (![self verifyEntryState:state fresh:fresh operationCancellation:nil error:error]) return nil;
	} else if (![self revalidateEntryState:state fresh:NO error:error]) {
		return nil;
	}
	[_lock lock];
	if (_closed || _closing || _invalidated || state.invalid) {
		NSError *handleFailure = _failureError;
		[_lock unlock];
		if (error != NULL) *error = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", state.generation, nil);
		return nil;
	}
	MADVerifiedResultLease *lease = [[MADVerifiedResultLease alloc] initWithHandle:self entry:state generation:state.generation];
	[_activeLeases addObject:lease];
	[_lock unlock];
	return lease;
}

- (nullable id<MADVerifiedRowLease>)newLeaseForEntryGeneration:(NSString *)generation
										  freshContentVerification:(BOOL)fresh
															error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (generation == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"missing_generation",
			@"An entry generation is required.", nil, nil);
		return nil;
	}
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByGeneration[generation];
	[_lock unlock];
	return [self leaseForEntryState:state fresh:fresh error:error];
}

#pragma mark - Verification

- (BOOL)verifyEntryState:(MADVerifiedEntryState *)state
				   fresh:(BOOL)fresh
	   operationCancellation:(nullable BOOL (^)(void))operationCancellation
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return NO;
	}
	MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
	MADVerifiedResult *cleanupHandle = self;
	BOOL result = NO;
	BOOL countedVerification = NO;
	[state.verificationLock lock];
	@try {
		[_lock lock];
		BOOL handleBad = _closed || _closing || _invalidated;
		if (!handleBad) {
			_activeVerifications += 1;
			countedVerification = YES;
		}
		NSError *handleFailure = [_failureError copy];
		BOOL (^cancellation)(void) = _cancellation;
		BOOL (^effectiveCancellation)(void) = cancellation;
		if (operationCancellation != NULL) {
			effectiveCancellation = ^BOOL{
				return MADVerifiedCancellationRequested(cancellation) ||
					MADVerifiedCancellationRequested(operationCancellation);
			};
		}
		BOOL hasOpenVerifiedDescriptor = (state.rowAdapter == MADVerifiedResultAdapterDescriptorPath)
			? (state.rowFD >= 0)
			: (state.rowAdapter == MADVerifiedResultAdapterPrivateSnapshot ? (state.snapshotFD >= 0) : NO);
		BOOL needsRow = (!state.rowContentVerified || fresh || !hasOpenVerifiedDescriptor);
		MADReceiptV3ResultEntry *receiptEntry = state.receiptEntry;
		NSURL *rowURL = state.rowURL;
		NSURL *mapURL = state.mapURL;
		BOOL needMap = (state.mapData == nil);
		BOOL entryInvalid = state.invalid;
		NSError *entryFailure = [state.invalidError copy];
		[_lock unlock];
		if (handleBad) {
			if (error != NULL) *error = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
			return NO;
		}
		if (MADVerifiedCancellationRequested(cancellation)) {
			NSError *cancelled = MADVerifiedCancelledError();
			[self markHandleCancelledWithError:cancelled actions:actions];
			if (error != NULL) *error = cancelled;
			return NO;
		}
		if (MADVerifiedCancellationRequested(operationCancellation)) {
			if (error != NULL) *error = MADVerifiedCancelledError();
			return NO;
		}
		if (entryInvalid) {
			NSError *preserved = entryFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
				@"The verified result entry is no longer valid.", state.generation, nil);
			if (error != NULL) *error = preserved;
			return NO;
		}
		// Map bytes for an entry whose map was not already retained.
		if (needMap && state.mapData == nil) {
			uint64_t declaredMapBytes = receiptEntry.integrity.columnMapBytes;
			if (declaredMapBytes > MADVerifiedMaximumColumnMapBytesValue()) {
				NSError *tooLarge = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"column_map_too_large",
					@"The retained column map is too large for this build.", state.generation, nil);
				// A capacity/unsupported refusal is diagnostic, not corruption:
				// leave the entry retryable and let the caller record Unavailable.
				if (error != NULL) *error = tooLarge;
				return NO;
			}
			NSError *budgetError = nil;
			if (![self reserveMapBytes:declaredMapBytes error:&budgetError]) {
				if (error != NULL) *error = budgetError;
				return NO;
			}
			NSData *mapData = nil;
			MADReceiptV3MapObservation *observation = nil;
			uint64_t mapBytes = 0;
			NSError *mapError = nil;
			if (!MADVerifiedVerifyMapFile(mapURL, receiptEntry, effectiveCancellation, &mapData, &observation, &mapBytes, &mapError)) {
				[self releaseMapBytes:declaredMapBytes];
				if (mapError == nil) {
					mapError = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_verify_failed",
						@"The retained column map could not be verified.", state.generation, nil);
				}
				if (MADVerifiedErrorIsCancellation(mapError)) {
					if (MADVerifiedCancellationRequested(cancellation)) {
						[self markHandleCancelledWithError:mapError actions:actions];
					}
				} else {
					NSError *classified = nil;
					MADVerifiedFailureClass cls = MADVerifiedClassifyFailure(mapError, nil, state.generation, &classified);
					if (classified == nil) classified = mapError;
					mapError = classified;
					if (cls == MADVerifiedFailureClassConfirmedDamage) {
						[self markEntryInvalid:state error:classified actions:actions];
					} else if (cls == MADVerifiedFailureClassCancelled) {
						if (MADVerifiedCancellationRequested(cancellation)) {
							[self markHandleCancelledWithError:classified actions:actions];
						}
					}
					// IO/resource/unsupported refusals remain retryable; the
					// caller records them as Unavailable without damage.
				}
				if (error != NULL) *error = mapError;
				return NO;
			}
			[_lock lock];
			state.mapData = mapData;
			state.observedColumnMapSha256 = observation.observedColumnMapSha256;
			state.observedColumnMapBytes = (uint64_t)observation.observedColumnMapBytes.unsignedLongLongValue;
			_totalMapBytesVerified += mapBytes;
			MADVerifiedRecordVerifiedMapBytes(mapBytes);
			[self bumpStateEpochLocked];
			[_lock unlock];
		}
		if (!needsRow) {
			result = YES;
			return YES;
		}
		BOOL mustOpen = !hasOpenVerifiedDescriptor;
		MADVerifiedResultAdapter adapter = MADVerifiedResultAdapterAutomatic;
		if (mustOpen) {
			NSString *prefix = nil;
			[_lock lock];
			prefix = [self descriptorPathPrefixLocked];
			MADVerifiedResultAdapter requested = _options.adapter;
			[_lock unlock];
			if (requested == MADVerifiedResultAdapterAutomatic) {
				adapter = (prefix.length > 0) ? MADVerifiedResultAdapterDescriptorPath : MADVerifiedResultAdapterPrivateSnapshot;
			} else if (requested == MADVerifiedResultAdapterDescriptorPath) {
				if (prefix.length == 0) {
					NSError *unavailable = MADVerifiedError(MADVerifiedResultErrorAdapterUnavailable, @"unsupported_publication", @"descriptor_path_unavailable",
						@"Descriptor-bound verified connections are not available on this platform.", state.generation, nil);
					if (error != NULL) *error = unavailable;
					return NO;
				}
				adapter = MADVerifiedResultAdapterDescriptorPath;
			} else {
				adapter = MADVerifiedResultAdapterPrivateSnapshot;
			}
			NSString *rowPath = rowURL.path;
			NSError *sidecarError = nil;
			if (!MADVerifiedCheckNoSidecars(rowPath, @"row_file", state.generation, &sidecarError)) {
				if (error != NULL) *error = sidecarError;
				return NO;
			}
			NSError *storageError = nil;
			if (![MADPrivateStorage validateManagedFileAtURL:rowURL error:&storageError]) {
				if (error != NULL) *error = MADVerifiedErrorForStorage(storageError, @"row_file_unavailable",
					@"The published row database is missing or not owner-private.");
				return NO;
			}
			NSError *claimError = nil;
			MADPrivateVerifiedReaderClaim *claim = [MADPrivateStorage acquireVerifiedReaderClaimAtURL:rowURL error:&claimError];
			if (claim == nil) {
				if (error != NULL) {
					if (claimError != nil && [claimError.domain isEqualToString:MADPrivateStorageErrorDomain] &&
						claimError.code == MADPrivateStorageErrorDatabaseInUse) {
						*error = MADVerifiedError(MADVerifiedResultErrorDatabaseInUse, nil, @"database_in_use",
							@"The row database is in use by an active SQLite connection.", state.generation, claimError);
					} else {
						*error = MADVerifiedErrorForStorage(claimError, @"row_file_claim_failed",
							@"The row database could not be claimed for verified reading.");
					}
				}
				return NO;
			}
			state.readerClaim = claim;
			MADVerifiedFileIdentity identity;
			int sourceFD = -1;
			NSError *openError = nil;
			if (!MADVerifiedOpenVerifiedFileReadOnly(rowURL, @"row_file", &identity, &sourceFD, &openError)) {
				[claim releaseClaim];
				state.readerClaim = nil;
				if (error != NULL) *error = openError;
				return NO;
			}
			NSError *sidecarError2 = nil;
			if (!MADVerifiedCheckNoSidecars(rowPath, @"row_file", state.generation, &sidecarError2)) {
				MADVerifiedCloseFD(&sourceFD);
				[claim releaseClaim];
				state.readerClaim = nil;
				if (error != NULL) *error = sidecarError2;
				return NO;
			}
			if (identity.size != receiptEntry.integrity.rowFileBytes) {
				MADVerifiedCloseFD(&sourceFD);
				[claim releaseClaim];
				state.readerClaim = nil;
				if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_length_mismatch",
					@"The verified row database length disagrees with the receipt.", state.generation, nil);
				return NO;
			}
			MADVerifiedRunInterlock(@"row_open_before_hash");
			if (adapter == MADVerifiedResultAdapterDescriptorPath) {
				uint64_t observed = 0;
				NSError *hashError = nil;
				if (!MADVerifiedHashDescriptor(sourceFD, receiptEntry.integrity.rowFileBytes, receiptEntry.integrity.rowFileSha256,
											   effectiveCancellation, &observed, &hashError)) {
					MADVerifiedCloseFD(&sourceFD);
					[claim releaseClaim];
					state.readerClaim = nil;
					if (hashError == nil) {
						hashError = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"row_file_hash_failed",
							@"The verified row database could not be hashed to the recorded length.", state.generation, nil);
					}
					if (MADVerifiedErrorIsCancellation(hashError)) {
						if (MADVerifiedCancellationRequested(cancellation)) {
							[self markHandleCancelledWithError:hashError actions:actions];
						}
					} else if (MADVerifiedErrorHasResourceCause(hashError)) {
						// I/O or resource failure while hashing is not corruption and
						// leaves the entry retryable.
					} else {
						[self markEntryInvalid:state error:hashError actions:actions];
					}
					if (error != NULL) *error = hashError;
					return NO;
				}
				MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(sourceFD);
				if (!MADVerifiedFileIdentityEqual(&identity, &after)) {
					MADVerifiedCloseFD(&sourceFD);
					[claim releaseClaim];
					state.readerClaim = nil;
					NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
						@"The verified row database changed during verification.", state.generation, nil);
					[self markEntryInvalid:state error:changed actions:actions];
					if (error != NULL) *error = changed;
					return NO;
				}
				MADVerifiedRunInterlock(@"row_hashed_before_store");
				[_lock lock];
				BOOL live = !_closed && !_closing && !_invalidated && !state.invalid;
				if (!live) {
					[_lock unlock];
					MADVerifiedCloseFD(&sourceFD);
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
						@"The verified result handle is closed or invalidated.", state.generation, nil);
					return NO;
				}
				NSString *prefixLocked = [self descriptorPathPrefixLocked];
				NSString *uri = [NSString stringWithFormat:@"file:%@%d?mode=ro&immutable=1", prefixLocked, sourceFD];
				NSURL *boundURL = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%@%d", prefixLocked, sourceFD]];
				state.rowFD = sourceFD;
				state.rowIdentity = identity;
				state.sqliteFilename = uri;
				state.boundDatabaseURL = boundURL;
				state.rowAdapter = MADVerifiedResultAdapterDescriptorPath;
				state.observedRowFileSha256 = receiptEntry.integrity.rowFileSha256;
				state.observedRowFileBytes = observed;
				state.rowContentVerified = YES;
				state.digestVerified = YES;
				[self bumpStateEpochLocked];
				_totalRowBytesVerified += observed;
				MADVerifiedRecordVerifiedRowBytes(observed);
				_adapterUsed = MADVerifiedResultAdapterDescriptorPath;
				[_lock unlock];
			} else {
				// Owner-private verified snapshot: synchronize first directory creation
				// under the handle lock, copy/hash the source, verify the finalized
				// snapshot bytes, and bind SQLite to that verified object.
				NSURL *snapshotDirectory = nil;
				NSError *dirError = nil;
				NSError *stopFailure = nil;
				[_lock lock];
				BOOL live = !_closed && !_closing && !_invalidated;
				BOOL handleStopped = !live;
				if (handleStopped) stopFailure = [_failureError copy];
				if (live && _snapshotDirectoryURL == nil) {
					NSString *dirName = [NSString stringWithFormat:@"mad-verified-%@", NSUUID.UUID.UUIDString.lowercaseString];
					NSURL *dirURL = [[MADURLFactory newURLLocalTemporaryDirectory] URLByAppendingPathComponent:dirName isDirectory:YES];
					if ([MADPrivateStorage prepareManagedDirectoryAtURL:dirURL createIfMissing:YES error:&dirError]) {
						_snapshotDirectoryURL = dirURL;
					} else {
						live = NO;
					}
				}
				snapshotDirectory = _snapshotDirectoryURL;
				[_lock unlock];
				if (handleStopped) {
					MADVerifiedCloseFD(&sourceFD);
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error != NULL) *error = stopFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
						@"The verified result handle is closed or invalidated.", state.generation, nil);
					return NO;
				}
				if (!live || snapshotDirectory == nil) {
					MADVerifiedCloseFD(&sourceFD);
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error != NULL) *error = MADVerifiedErrorForStorage(dirError, @"snapshot_directory_failed",
						@"The verified snapshot directory could not be created.");
					return NO;
				}
				NSURL *snapshotURL = [snapshotDirectory URLByAppendingPathComponent:
					[NSString stringWithFormat:@"%@.maddb", state.generation]];
				__block NSError *copyError = nil;
				__block uint64_t copied = 0;
				BOOL wrote = [MADPrivateStorage writePrivateFileAtURL:snapshotURL durable:NO error:&copyError writer:^BOOL(NSURL *temporaryURL, NSError * _Nullable __autoreleasing *writerError) {
					NSError *local = nil;
					BOOL okCopy = MADVerifiedCopyAndHashToSnapshot(sourceFD, receiptEntry.integrity.rowFileBytes,
																   receiptEntry.integrity.rowFileSha256, temporaryURL,
																   effectiveCancellation, &copied, &local);
					if (!okCopy && writerError != NULL) *writerError = local;
					return okCopy;
				}];
				MADVerifiedFileIdentity afterCopy = MADVerifiedIdentityFromFD(sourceFD);
				MADVerifiedCloseFD(&sourceFD);
				if (!wrote) {
					[claim releaseClaim];
					state.readerClaim = nil;
					if (copyError == nil) {
						copyError = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_create_failed",
							@"The verified snapshot could not be created.", state.generation, nil);
					}
					if (MADVerifiedErrorIsCancellation(copyError)) {
						if (MADVerifiedCancellationRequested(cancellation)) {
							[self markHandleCancelledWithError:copyError actions:actions];
						}
					}
					if (error != NULL) *error = copyError;
					return NO;
				}
				if (!MADVerifiedFileIdentityEqual(&identity, &afterCopy)) {
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_changed_during_verification",
						@"The verified row database changed during verification.", state.generation, nil);
					[self markEntryInvalid:state error:changed actions:actions];
					if (error != NULL) *error = changed;
					return NO;
				}
				MADVerifiedRunInterlock(@"row_hashed_before_store");
				MADVerifiedFileIdentity snapshotIdentity;
				int snapshotFD = -1;
				NSError *snapshotOpenError = nil;
				if (!MADVerifiedOpenVerifiedFileReadOnly(snapshotURL, @"snapshot", &snapshotIdentity, &snapshotFD, &snapshotOpenError)) {
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error != NULL) *error = snapshotOpenError ?: MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_open_failed",
						@"The verified snapshot could not be opened.", state.generation, nil);
					return NO;
				}
				if (snapshotIdentity.size != receiptEntry.integrity.rowFileBytes) {
					MADVerifiedCloseFD(&snapshotFD);
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_length_mismatch",
						@"The verified snapshot length disagrees with the receipt.", state.generation, nil);
					[self markEntryInvalid:state error:changed actions:actions];
					if (error != NULL) *error = changed;
					return NO;
				}
				NSError *snapshotHashError = nil;
				if (!MADVerifiedHashDescriptor(snapshotFD, receiptEntry.integrity.rowFileBytes,
											   receiptEntry.integrity.rowFileSha256, effectiveCancellation, NULL, &snapshotHashError)) {
					MADVerifiedCloseFD(&snapshotFD);
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					if (snapshotHashError == nil) {
						snapshotHashError = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"snapshot_hash_failed",
							@"The verified snapshot could not be hashed.", state.generation, nil);
					}
					if (MADVerifiedErrorIsCancellation(snapshotHashError)) {
						if (MADVerifiedCancellationRequested(cancellation)) {
							[self markHandleCancelledWithError:snapshotHashError actions:actions];
						}
					} else if (MADVerifiedErrorHasResourceCause(snapshotHashError)) {
						// Resource/I/O failures while verifying the snapshot are not
						// corruption and leave the entry retryable.
					} else {
						[self markEntryInvalid:state error:snapshotHashError actions:actions];
					}
					if (error != NULL) *error = snapshotHashError;
					return NO;
				}
				MADVerifiedFileIdentity afterHash = MADVerifiedIdentityFromFD(snapshotFD);
				MADVerifiedFileIdentity afterHashPath = MADVerifiedIdentityFromPath(snapshotURL.path);
				if (!MADVerifiedFileIdentityEqual(&snapshotIdentity, &afterHash) ||
					!MADVerifiedFileIdentityEqual(&snapshotIdentity, &afterHashPath)) {
					MADVerifiedCloseFD(&snapshotFD);
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					NSError *changed = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"snapshot_changed_during_verification",
						@"The verified snapshot changed during verification.", state.generation, nil);
					[self markEntryInvalid:state error:changed actions:actions];
					if (error != NULL) *error = changed;
					return NO;
				}
				if (MADVerifiedCancellationRequested(effectiveCancellation)) {
					MADVerifiedCloseFD(&snapshotFD);
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					NSError *cancelled = MADVerifiedCancelledError();
					if (MADVerifiedCancellationRequested(cancellation)) {
						[self markHandleCancelledWithError:cancelled actions:actions];
					}
					if (error != NULL) *error = cancelled;
					return NO;
				}
				NSString *uri = nil;
				if (prefix.length > 0) {
					uri = [NSString stringWithFormat:@"file:%@%d?mode=ro&immutable=1", prefix, snapshotFD];
				} else {
					uri = [NSString stringWithFormat:@"%@?mode=ro&immutable=1", snapshotURL.absoluteString];
				}
				[_lock lock];
				BOOL liveStore = !_closed && !_closing && !_invalidated && !state.invalid;
				if (!liveStore) {
					[_lock unlock];
					MADVerifiedCloseFD(&snapshotFD);
					[[NSFileManager defaultManager] removeItemAtURL:snapshotURL error:NULL];
					[claim releaseClaim];
					state.readerClaim = nil;
					if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
						@"The verified result handle is closed or invalidated.", state.generation, nil);
					return NO;
				}
				state.snapshotURL = snapshotURL;
				state.snapshotFD = snapshotFD;
				state.snapshotIdentity = snapshotIdentity;
				state.rowIdentity = identity;
				state.sqliteFilename = uri;
				state.boundDatabaseURL = snapshotURL;
				state.rowAdapter = MADVerifiedResultAdapterPrivateSnapshot;
				state.observedRowFileSha256 = receiptEntry.integrity.rowFileSha256;
				state.observedRowFileBytes = receiptEntry.integrity.rowFileBytes;
				state.rowContentVerified = YES;
				state.digestVerified = YES;
				[self bumpStateEpochLocked];
				_totalRowBytesVerified += receiptEntry.integrity.rowFileBytes * 2ULL;
				MADVerifiedRecordVerifiedRowBytes(receiptEntry.integrity.rowFileBytes * 2ULL);
				_totalSnapshotBytesCopied += copied;
				MADVerifiedRecordCopiedSnapshotBytes(copied);
				_adapterUsed = MADVerifiedResultAdapterPrivateSnapshot;
				[_lock unlock];
			}
			result = YES;
			return YES;
		}
		result = [self revalidateEntryStateLocked:state fresh:fresh actionsSlot:&actions
							 operationCancellation:operationCancellation error:error];
		return result;
	} @finally {
		[state.verificationLock unlock];
		MADVerifiedFinishEntryVerification(cleanupHandle, countedVerification, actions);
	}
}

// Runs outside the @finally outline; Windows GNUstep Clang does not capture
// method self correctly in outlined @finally bodies.
- (void)finishVerifyEntryStateCleanupCounted:(BOOL)countedVerification
									 actions:(MADVerifiedPendingActions *)actions {
	if (countedVerification) {
		[_lock lock];
		if (_activeVerifications > 0) _activeVerifications -= 1;
		[_lock unlock];
	}
	MADVerifiedActionScopeEnd(actions);
	if (countedVerification) {
		[_lock lock];
		BOOL shouldCleanup = (_invalidated || _closing) && _activeLeases.count == 0 &&
			_activeVerifications == 0 && _pendingConnectionCount == 0;
		[_lock unlock];
		if (shouldCleanup) [self cleanupResources];
	}
}

- (BOOL)verifyFreshForQueryIdentifiers:(NSArray<NSString *> *)queryIdentifiers
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_lock lock];
	NSMutableArray<MADVerifiedEntryState *> *states = [NSMutableArray array];
	if (queryIdentifiers == nil || queryIdentifiers.count == 0) {
		for (MADVerifiedEntryState *state in _orderedEntries) {
			if (state.rowContentVerified) [states addObject:state];
		}
	} else {
		for (NSString *identifier in queryIdentifiers) {
			MADVerifiedEntryState *state = _entriesByQueryIdentifier[identifier];
			if (state == nil) {
				[_lock unlock];
				if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
					@"The requested result entry is not part of this verified publication.", nil, nil);
				return NO;
			}
			[states addObject:state];
		}
	}
	[_lock unlock];
	for (MADVerifiedEntryState *state in states) {
		if (![self verifyEntryState:state fresh:YES operationCancellation:nil error:error]) return NO;
	}
	return YES;
}

- (nullable MADDataTableFast *)loadVerifiedTableForEntryState:(MADVerifiedEntryState *)state
														 fresh:(BOOL)fresh
										 structuralObservation:(MADDataTableStructuralObservation * _Nullable * _Nullable)outObservation
													  failure:(NSError * _Nullable __autoreleasing * _Nullable)outFailure
													  class:(MADVerifiedFailureClass *)outClass
									  operationCancellation:(nullable BOOL (^)(void))operationCancellation {
	if (outObservation != NULL) *outObservation = nil;
	if (outFailure != NULL) *outFailure = nil;
	if (outClass != NULL) *outClass = MADVerifiedFailureClassNone;
	if (state == nil) {
		NSError *failure = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		if (outFailure != NULL) *outFailure = failure;
		if (outClass != NULL) *outClass = MADVerifiedFailureClassInvalidated;
		return nil;
	}
	[_lock lock];
	BOOL alreadyInvalid = state.invalid;
	NSError *preservedInvalid = [state.invalidError copy];
	BOOL handleUsable = !_closed && !_closing && !_invalidated;
	NSError *handleFailure = [_failureError copy];
	NSString *generation = state.generation;
	BOOL (^cancellation)(void) = _cancellation;
	[_lock unlock];
	if (alreadyInvalid) {
		NSError *failure = preservedInvalid ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
			@"The verified result entry is no longer valid.", generation, nil);
		MADVerifiedFailureClass cls = MADVerifiedFailureClassInvalidated;
		if ([failure.domain isEqualToString:MADVerifiedResultErrorDomain]) {
			NSString *category = failure.userInfo[MADVerifiedResultFailureCategoryErrorKey];
			if ([category isEqualToString:@"content_digest_mismatch"] || [category isEqualToString:@"structural_damage"] ||
				[category isEqualToString:@"inconsistent_metadata"]) {
				cls = MADVerifiedFailureClassConfirmedDamage;
			}
		}
		if (outFailure != NULL) *outFailure = failure;
		if (outClass != NULL) *outClass = cls;
		return nil;
	}
	if (!handleUsable) {
		NSError *failure = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", generation, nil);
		if (outFailure != NULL) *outFailure = failure;
		if (outClass != NULL) *outClass = MADVerifiedErrorIsCancellation(failure)
			? MADVerifiedFailureClassCancelled : MADVerifiedFailureClassInvalidated;
		return nil;
	}
	if (MADVerifiedCancellationRequested(cancellation)) {
		NSError *cancelled = MADVerifiedCancelledError();
		MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
		[self markHandleCancelledWithError:cancelled actions:actions];
		MADVerifiedActionScopeEnd(actions);
		if (outFailure != NULL) *outFailure = cancelled;
		if (outClass != NULL) *outClass = MADVerifiedFailureClassCancelled;
		return nil;
	}
	if (MADVerifiedCancellationRequested(operationCancellation)) {
		if (outFailure != NULL) *outFailure = MADVerifiedCancelledError();
		if (outClass != NULL) *outClass = MADVerifiedFailureClassCancelled;
		return nil;
	}
	NSError *verifyError = nil;
	if (![self verifyEntryState:state fresh:fresh operationCancellation:operationCancellation error:&verifyError]) {
		if (verifyError == nil) {
			verifyError = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"entry_verification_failed",
				@"The verified result entry could not be verified.", generation, nil);
		}
		NSError *classified = nil;
		MADVerifiedFailureClass cls = MADVerifiedClassifyFailure(verifyError, nil, generation, &classified);
		if (classified == nil) classified = verifyError;
		BOOL operationOnlyCancellation = (cls == MADVerifiedFailureClassCancelled) &&
			MADVerifiedCancellationRequested(operationCancellation) &&
			!MADVerifiedCancellationRequested(cancellation);
		if (!operationOnlyCancellation &&
			(cls == MADVerifiedFailureClassConfirmedDamage || cls == MADVerifiedFailureClassUnavailable ||
			 cls == MADVerifiedFailureClassCancelled || cls == MADVerifiedFailureClassInvalidated)) {
			[self recordStructuralObservation:nil forState:state error:classified class:cls];
		}
		if (outFailure != NULL) *outFailure = classified;
		if (outClass != NULL) *outClass = cls;
		return nil;
	}
	[_lock lock];
	NSData *mapData = state.mapData;
	NSURL *rowURL = state.rowURL;
	BOOL stateUsable = !_closed && !_closing && !_invalidated && !state.invalid && state.rowContentVerified;
	[_lock unlock];
	if (!stateUsable || mapData == nil || rowURL == nil) {
		NSError *failure = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_not_usable",
			@"The verified result entry is no longer usable.", generation, nil);
		if (outFailure != NULL) *outFailure = failure;
		if (outClass != NULL) *outClass = MADVerifiedFailureClassInvalidated;
		return nil;
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:0];
	NSError *loadError = nil;
	MADDataTableStructuralObservation *tableObservation = nil;
	BOOL loaded = [table loadVerifiedMapData:mapData
							 entryGeneration:generation
							  rowDatabaseURL:rowURL
							  verifiedSource:self
					   structuralObservation:&tableObservation
									   error:&loadError];
	if (!loaded) {
		[table closeConnections];
		NSError *raw = loadError ?: tableObservation.failureError;
		NSError *classified = nil;
		MADVerifiedFailureClass cls = MADVerifiedClassifyFailure(raw, tableObservation, generation, &classified);
		if (cls == MADVerifiedFailureClassNone) {
			classified = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"verified_table_load_failed",
				@"The verified result table could not be loaded.", generation, raw);
			cls = MADVerifiedFailureClassUnavailable;
		}
		if (tableObservation != nil) {
			[self recordStructuralObservation:tableObservation forState:state error:classified class:cls];
		} else {
			[self recordStructuralObservation:nil forState:state error:classified class:cls];
		}
		if (outObservation != NULL) *outObservation = tableObservation;
		if (outFailure != NULL) *outFailure = classified;
		if (outClass != NULL) *outClass = cls;
		return nil;
	}
	if (tableObservation == nil || !tableObservation.structurallyConsistent) {
		[table closeConnections];
		NSError *failure = MADVerifiedError(MADVerifiedResultErrorStructuralDamage, @"structural_damage", @"row_schema_mismatch",
			@"The verified row database structure could not be confirmed against the retained column map.", generation, loadError);
		[self recordStructuralObservation:tableObservation forState:state error:failure class:MADVerifiedFailureClassConfirmedDamage];
		if (outObservation != NULL) *outObservation = tableObservation;
		if (outFailure != NULL) *outFailure = failure;
		if (outClass != NULL) *outClass = MADVerifiedFailureClassConfirmedDamage;
		return nil;
	}
	[_lock lock];
	BOOL stillLive = !_closed && !_closing && !_invalidated && !state.invalid && state.rowContentVerified;
	NSError *failureAfter = [_failureError copy];
	[_lock unlock];
	if (!stillLive) {
		[table closeConnections];
		NSError *failure = failureAfter ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_not_usable",
			@"The verified result entry is no longer usable.", generation, nil);
		if (outObservation != NULL) *outObservation = tableObservation;
		if (outFailure != NULL) *outFailure = failure;
		if (outClass != NULL) *outClass = MADVerifiedErrorIsCancellation(failure)
			? MADVerifiedFailureClassCancelled : MADVerifiedFailureClassInvalidated;
		return nil;
	}
	[self recordStructuralObservation:tableObservation forState:state error:nil class:MADVerifiedFailureClassNone];
	if (outObservation != NULL) *outObservation = tableObservation;
	return table;
}

- (MADDataTableFast *)newVerifiedTableForQueryIdentifier:(NSString *)queryIdentifier
								   freshContentVerification:(BOOL)fresh
													 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (queryIdentifier == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"missing_query_identifier",
			@"A query identifier is required.", nil, nil);
		return nil;
	}
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByQueryIdentifier[queryIdentifier];
	[_lock unlock];
	if (state == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
			@"The requested result entry is not part of this verified publication.", nil, nil);
		return nil;
	}
	NSError *failure = nil;
	MADVerifiedFailureClass cls = MADVerifiedFailureClassNone;
	MADDataTableFast *table = [self loadVerifiedTableForEntryState:state
															  fresh:fresh
											  structuralObservation:NULL
														   failure:&failure
															 class:&cls
											 operationCancellation:nil];
	if (table == nil) {
		if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_not_usable",
			@"The verified result entry is no longer usable.", state.generation, nil);
		return nil;
	}
	return table;
}

- (nullable id<MADVerifiedTableBinding>)verifiedTableBindingWithMapData:(NSData *)mapData
														 entryGeneration:(NSString *)entryGeneration
														  rowDatabaseURL:(NSURL *)rowDatabaseURL
																   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (mapData == nil || entryGeneration == nil || rowDatabaseURL == nil) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"missing_table_binding",
			@"The verified table binding inputs are incomplete.", nil, nil);
		return nil;
	}
	[_lock lock];
	MADVerifiedEntryState *state = _entriesByGeneration[entryGeneration];
	BOOL usable = state != nil && !_closed && !_closing && !_invalidated && !state.invalid &&
		state.rowContentVerified && state.mapData != nil && [state.generation isEqualToString:entryGeneration] &&
		[state.mapData isEqualToData:mapData] && [state.rowURL isEqual:rowDatabaseURL];
	NSURL *rowURL = state.rowURL;
	[_lock unlock];
	if (!usable) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"table_binding_mismatch",
			@"The verified table binding does not match the verified entry and retained map.", entryGeneration, nil);
		return nil;
	}
	return [[MADVerifiedTableBindingObject alloc] initWithHandle:self
													entryState:state
											   entryGeneration:entryGeneration
												rowDatabaseURL:rowURL];
}

- (MADReportExportSource *)newVerifiedExportSourceForQueryIdentifier:(NSString *)queryIdentifier
															   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADDataTableFast *table = [self newVerifiedTableForQueryIdentifier:queryIdentifier freshContentVerification:NO error:error];
	if (table == nil) return nil;
	MADReportExportSource *source = [MADReportExportSource verifiedSourceWithTable:table error:error];
	if (source == nil) [table closeConnections];
	return source;
}

- (void)completeObservation:(MADVerifiedResultObservation *)observation
		requestedIdentifiers:(NSArray<NSString *> *)requested
			 entryFailures:(NSDictionary<NSString *, NSError *> *)entryFailures
			requestFailure:(NSError *)requestFailure
			 invalidRequest:(BOOL)invalidRequest
			selectionOwned:(BOOL)selectionOwned
			  workAccount:(MADVerifiedWorkAccount *)workAccount
				   failure:(NSError * _Nullable __autoreleasing * _Nullable)errorOut {
	[_lock lock];
	uint64_t mapAfter = _totalMapBytesVerified;
	uint64_t rowAfter = _totalRowBytesVerified;
	uint64_t copyAfter = _totalSnapshotBytesCopied;
	BOOL live = !_closed && !_closing && !_invalidated;
	NSError *handleFailure = [_failureError copy];
	uint64_t epoch = _stateEpoch;
	BOOL selectionCurrent = selectionOwned && live;
	BOOL metadataValidated = observation.metadataValidated;
	NSMutableArray<MADVerifiedResultEntryObservation *> *entryObservations =
		[NSMutableArray arrayWithCapacity:requested.count];
	for (NSString *identifier in requested) {
		MADVerifiedEntryState *state = _entriesByQueryIdentifier[identifier];
		if (state == nil) continue;
		MADVerifiedResultEntryObservation *entry =
			[self entryObservationForState:state
						  selectionCurrent:selectionCurrent
					   metadataValidated:metadataValidated
								 operation:observation.operation];
		NSError *entryFailure = entryFailures[identifier];
		if (entryFailure == nil && !selectionCurrent) {
			entryFailure = requestFailure ?: handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
		}
		entry.failureError = entryFailure;
		if (entryFailure != nil) entry.rowConsumptionPermitted = NO;
		[entryObservations addObject:entry];
	}
	NSMutableArray<NSString *> *canonicalSelected = [NSMutableArray arrayWithCapacity:requested.count];
	for (NSString *identifier in requested) {
		[canonicalSelected addObject:[identifier copy]];
	}
	observation.selectedQueryIdentifiers = [canonicalSelected copy];
	observation.entries = [entryObservations copy];
	observation.handleIdentifier = _handleIdentifier ?: @"";
	observation.stateEpoch = epoch;
	observation.selectionCurrent = selectionCurrent;
	observation.totalMapBytesVerified = mapAfter;
	observation.totalRowBytesHashed = rowAfter;
	observation.totalSnapshotBytesCopied = copyAfter;
	observation.mapBytesVerifiedDuringObservation = workAccount != nil ? workAccount->mapBytes : 0;
	observation.rowBytesHashedDuringObservation = workAccount != nil ? workAccount->rowBytes : 0;
	observation.snapshotBytesCopiedDuringObservation = workAccount != nil ? workAccount->copyBytes : 0;
	NSError *firstFailure = nil;
	for (NSString *identifier in requested) {
		NSError *entryFailure = entryFailures[identifier];
		if (entryFailure != nil) {
			firstFailure = entryFailure;
			break;
		}
	}
	if (firstFailure == nil && invalidRequest) firstFailure = requestFailure;
	if (firstFailure == nil && !live) {
		firstFailure = requestFailure ?: handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", nil, nil);
	}
	if (firstFailure == nil && requestFailure != nil) firstFailure = requestFailure;
	observation.failureError = firstFailure;
	observation.cancelled = (firstFailure != nil && MADVerifiedErrorIsCancellation(firstFailure)) ||
		MADVerifiedErrorIsCancellation(handleFailure);
	BOOL allStructureValid = entryObservations.count > 0;
	BOOL allContentVerified = entryObservations.count > 0;
	BOOL allEntriesPermitted = entryObservations.count > 0;
	BOOL anyStructureInvalid = NO, anyStructureUnavailable = NO, anyStructureUnobserved = NO;
	BOOL anyContentInvalid = NO, anyContentUnchecked = NO;
	for (MADVerifiedResultEntryObservation *entry in entryObservations) {
		if (entry.structureState != MADVerifiedResultStructureStateValid || !entry.structurallyAvailable) {
			allStructureValid = NO;
		}
		if (entry.contentVerificationState != MADVerifiedResultContentStateVerified) {
			allContentVerified = NO;
		}
		if (!entry.rowConsumptionPermitted) allEntriesPermitted = NO;
		switch (entry.structureState) {
			case MADVerifiedResultStructureStateInvalid: anyStructureInvalid = YES; break;
			case MADVerifiedResultStructureStateUnavailable: anyStructureUnavailable = YES; break;
			case MADVerifiedResultStructureStateUnobserved: anyStructureUnobserved = YES; break;
			case MADVerifiedResultStructureStateValid: break;
		}
		switch (entry.contentVerificationState) {
			case MADVerifiedResultContentStateInvalid: anyContentInvalid = YES; break;
			case MADVerifiedResultContentStateUnchecked: anyContentUnchecked = YES; break;
			case MADVerifiedResultContentStateVerified: break;
		}
	}
	observation.structurallyAvailable = metadataValidated && selectionCurrent && allStructureValid;
	observation.contentVerified = metadataValidated && selectionCurrent && allContentVerified;
	BOOL mayConsume = (observation.operation == MADVerifiedResultOperationConsumeRows) &&
		metadataValidated && selectionCurrent && entryObservations.count > 0 &&
		allStructureValid && allContentVerified && allEntriesPermitted &&
		firstFailure == nil && !invalidRequest;
	observation.mayConsumeRows = mayConsume;
	if (!mayConsume) {
		for (MADVerifiedResultEntryObservation *entry in entryObservations) {
			entry.rowConsumptionPermitted = NO;
		}
	}
	if (mayConsume) {
		observation.rowConsumptionRefusalReason = nil;
	} else if (invalidRequest) {
		observation.rowConsumptionRefusalReason = @"invalid_selection";
	} else if (!selectionCurrent) {
		observation.rowConsumptionRefusalReason = observation.cancelled ? @"cancelled" : @"selection_invalidated";
	} else if (!metadataValidated) {
		observation.rowConsumptionRefusalReason = @"metadata_unvalidated";
	} else if (observation.operation != MADVerifiedResultOperationConsumeRows) {
		observation.rowConsumptionRefusalReason = @"inspection_only";
	} else if (anyStructureInvalid) {
		observation.rowConsumptionRefusalReason = @"structure_invalid";
	} else if (anyStructureUnavailable) {
		observation.rowConsumptionRefusalReason = @"structure_unavailable";
	} else if (anyStructureUnobserved) {
		observation.rowConsumptionRefusalReason = @"structure_unobserved";
	} else if (anyContentInvalid) {
		observation.rowConsumptionRefusalReason = @"content_invalid";
	} else if (anyContentUnchecked) {
		observation.rowConsumptionRefusalReason = @"content_unchecked";
	} else if (firstFailure != nil) {
		observation.rowConsumptionRefusalReason = @"operation_failed";
	} else {
		observation.rowConsumptionRefusalReason = @"not_ready";
	}
	[_lock unlock];
	if (errorOut != NULL) *errorOut = firstFailure;
}

- (MADVerifiedResultObservation *)observeOperation:(MADVerifiedResultOperation)operation
								  queryIdentifiers:(NSArray<NSString *> *)queryIdentifiers
									 freshContent:(BOOL)freshContent
											error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (error != NULL) *error = nil;
	MADVerifiedResultObservation *observation = [[MADVerifiedResultObservation alloc] init];
	observation.operation = operation;
	MADVerifiedWorkAccount *workAccount = [[MADVerifiedWorkAccount alloc] init];
	MADVerifiedPushWorkAccount(workAccount);
	[_lock lock];
	observation.publicationId = _publicationId ?: @"";
	observation.metadataSha256 = _metadataSha256 ?: @"";
	observation.metadataValidated = _metadataValidated;
	observation.wholePublicationMapsVerified = _wholePublicationMapsVerified;
	observation.checkedFacts = _checkedFacts;
	observation.warnings = _warnings ?: @[];
	BOOL handleLive = !_closed && !_closing && !_invalidated;
	NSError *handleFailure = [_failureError copy];
	BOOL (^cancellation)(void) = _cancellation;
	BOOL (^operationCancellation)(void) = ^{ return MADVerifiedOperationCancellationRequested(); };
	NSArray<NSString *> *defaultSelected = _selectedOrderedQueryIdentifiers ?: @[];
	NSDictionary<NSString *, MADVerifiedEntryState *> *entriesByQuery = _entriesByQueryIdentifier ?: @{};
	[_lock unlock];
	BOOL invalidRequest = NO;
	NSError *requestFailure = nil;
	NSArray<NSString *> *requested = nil;
	if (operation != MADVerifiedResultOperationInspectMetadata &&
		operation != MADVerifiedResultOperationInspectStructure &&
		operation != MADVerifiedResultOperationConsumeRows) {
		invalidRequest = YES;
		requestFailure = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"invalid_operation",
			@"The requested observation operation is not supported.", nil, nil);
	} else if (queryIdentifiers == nil || queryIdentifiers.count == 0) {
		requested = [defaultSelected copy];
		if (requested.count == 0) {
			invalidRequest = YES;
			requestFailure = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"empty_selection",
				@"No result entries are selected for observation.", nil, nil);
		}
	} else {
		NSMutableArray<NSString *> *ordered = [NSMutableArray arrayWithCapacity:queryIdentifiers.count];
		NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:queryIdentifiers.count];
		for (id identifier in queryIdentifiers) {
			if (![identifier isKindOfClass:[NSString class]] || ((NSString *)identifier).length == 0) {
				invalidRequest = YES;
				requestFailure = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"invalid_selection",
					@"A requested result entry identifier is malformed.", nil, nil);
				break;
			}
			// Capture an immutable canonical string now; caller-owned mutable
			// strings must not be able to rewrite this observation later.
			NSString *canonicalIdentifier = [((NSString *)identifier) copy];
			if ([seen containsObject:canonicalIdentifier]) {
				invalidRequest = YES;
				requestFailure = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"duplicate_query_identifier",
					@"A requested result entry identifier is duplicated.", nil, nil);
				break;
			}
			[seen addObject:canonicalIdentifier];
			if (entriesByQuery[canonicalIdentifier] == nil) {
				invalidRequest = YES;
				requestFailure = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"entry_not_found",
					@"The requested result entry is not part of this verified publication.", nil, nil);
				break;
			}
			[ordered addObject:canonicalIdentifier];
		}
		requested = [ordered copy];
	}
	if (invalidRequest) {
		[self completeObservation:observation
			 requestedIdentifiers:@[]
				   entryFailures:@{}
				  requestFailure:requestFailure
				  invalidRequest:YES
				  selectionOwned:NO
					workAccount:workAccount
						 failure:error];
		MADVerifiedPopWorkAccount();
		return observation;
	}
	if (!handleLive) {
		NSError *failure = handleFailure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", nil, nil);
		[self completeObservation:observation
			 requestedIdentifiers:requested
				   entryFailures:@{}
				  requestFailure:failure
				  invalidRequest:NO
				  selectionOwned:YES
					workAccount:workAccount
						 failure:error];
		MADVerifiedPopWorkAccount();
		return observation;
	}
	if (MADVerifiedCancellationRequested(cancellation)) {
		NSError *cancelled = MADVerifiedCancelledError();
		MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
		[self markHandleCancelledWithError:cancelled actions:actions];
		MADVerifiedActionScopeEnd(actions);
		[self completeObservation:observation
			 requestedIdentifiers:requested
				   entryFailures:@{}
				  requestFailure:cancelled
				  invalidRequest:NO
				  selectionOwned:YES
					workAccount:workAccount
						 failure:error];
		MADVerifiedPopWorkAccount();
		return observation;
	}
	if (MADVerifiedCancellationRequested(operationCancellation)) {
		[self completeObservation:observation
			 requestedIdentifiers:requested
				   entryFailures:@{}
				  requestFailure:MADVerifiedCancelledError()
				  invalidRequest:NO
				  selectionOwned:YES
					workAccount:workAccount
						 failure:error];
		MADVerifiedPopWorkAccount();
		return observation;
	}
	if (operation == MADVerifiedResultOperationInspectMetadata) {
		[self completeObservation:observation
			 requestedIdentifiers:requested
				   entryFailures:@{}
				  requestFailure:nil
				  invalidRequest:NO
				  selectionOwned:YES
					workAccount:workAccount
						 failure:error];
		MADVerifiedPopWorkAccount();
		return observation;
	}
	NSMutableDictionary<NSString *, NSError *> *entryFailures = [NSMutableDictionary dictionary];
	for (NSString *identifier in requested) {
		[_lock lock];
		MADVerifiedEntryState *state = _entriesByQueryIdentifier[identifier];
		BOOL liveNow = !_closed && !_closing && !_invalidated;
		NSError *handleFailureNow = [_failureError copy];
		BOOL stateInvalid = state.invalid;
		NSError *stateInvalidError = [state.invalidError copy];
		BOOL structureKnownValid = state.structureState == MADVerifiedResultStructureStateValid &&
			state.digestVerified && !state.invalid && state.rowContentVerified;
		[_lock unlock];
		if (state == nil) continue;
		if (!liveNow) {
			entryFailures[identifier] = handleFailureNow ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
				@"The verified result handle is closed or invalidated.", state.generation, nil);
			continue;
		}
		if (MADVerifiedCancellationRequested(cancellation)) {
			NSError *cancelled = MADVerifiedCancelledError();
			MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
			[self markHandleCancelledWithError:cancelled actions:actions];
			MADVerifiedActionScopeEnd(actions);
			entryFailures[identifier] = cancelled;
			continue;
		}
		if (MADVerifiedCancellationRequested(operationCancellation)) {
			entryFailures[identifier] = MADVerifiedCancelledError();
			continue;
		}
		if (stateInvalid) {
			entryFailures[identifier] = stateInvalidError ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"entry_invalid",
				@"The verified result entry is no longer valid.", state.generation, nil);
			continue;
		}
		if (!freshContent && structureKnownValid) {
			NSError *revalError = nil;
			if (![self validatePathStateForEntryState:state error:&revalError] ||
				![self revalidateEntryState:state fresh:NO operationCancellation:operationCancellation error:&revalError]) {
				if (revalError == nil) {
					revalError = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"entry_verification_failed",
						@"The verified result entry could not be revalidated.", state.generation, nil);
				}
				NSError *classified = nil;
				MADVerifiedFailureClass cls = MADVerifiedClassifyFailure(revalError, nil, state.generation, &classified);
				if (classified == nil) classified = revalError;
				BOOL operationOnlyCancellation = (cls == MADVerifiedFailureClassCancelled) &&
					MADVerifiedCancellationRequested(operationCancellation) &&
					!MADVerifiedCancellationRequested(cancellation);
				if (!operationOnlyCancellation) {
					[self recordStructuralObservation:nil forState:state error:classified class:cls];
				}
				entryFailures[identifier] = classified;
			}
			continue;
		}
		MADDataTableStructuralObservation *tableObservation = nil;
		NSError *loadFailure = nil;
		MADVerifiedFailureClass loadClass = MADVerifiedFailureClassNone;
		MADDataTableFast *table = [self loadVerifiedTableForEntryState:state
																 fresh:freshContent
												 structuralObservation:&tableObservation
															  failure:&loadFailure
																class:&loadClass
																operationCancellation:operationCancellation];
		if (table != nil) {
			// Inspections and the engine observation expose no rows; close the
			// temporary table so its lease balances immediately.
			[table closeConnections];
		} else {
			entryFailures[identifier] = loadFailure ?: MADVerifiedError(MADVerifiedResultErrorIO, nil, @"verified_table_load_failed",
				@"The verified result table could not be loaded.", state.generation, nil);
		}
	}
	[self completeObservation:observation
		 requestedIdentifiers:requested
			   entryFailures:entryFailures
			  requestFailure:nil
			  invalidRequest:NO
			  selectionOwned:YES
				workAccount:workAccount
					 failure:error];
	MADVerifiedPopWorkAccount();
	return observation;
}

- (BOOL)validateObservation:(MADVerifiedResultObservation *)observation
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (observation == nil || ![observation isKindOfClass:[MADVerifiedResultObservation class]]) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"observation_invalid",
			@"A verified-result observation is required.", nil, nil);
		return NO;
	}
	[_lock lock];
	NSString *handleIdentifier = [_handleIdentifier copy];
	NSString *publicationId = [_publicationId copy];
	NSString *metadataSha256 = [_metadataSha256 copy];
	BOOL metadataValidated = _metadataValidated;
	BOOL live = !_closed && !_closing && !_invalidated;
	NSError *failure = [_failureError copy];
	uint64_t epoch = _stateEpoch;
	NSDictionary<NSString *, MADVerifiedEntryState *> *entriesByQuery = [_entriesByQueryIdentifier copy] ?: @{};
	[_lock unlock];
	if (![observation.handleIdentifier isEqualToString:handleIdentifier]) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"observation_owner_mismatch",
			@"The observation belongs to a different verified-result handle.", nil, nil);
		return NO;
	}
	if (![observation.publicationId isEqualToString:(publicationId ?: @"")] ||
		![observation.metadataSha256 isEqualToString:(metadataSha256 ?: @"")]) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_publication_changed",
			@"The observation no longer matches this handle's publication.", nil, nil);
		return NO;
	}
	if (!metadataValidated) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_metadata_unvalidated",
			@"The observation's metadata is not validated.", nil, nil);
		return NO;
	}
	NSArray<NSString *> *selectedIdentifiers = observation.selectedQueryIdentifiers;
	NSArray<MADVerifiedResultEntryObservation *> *observedEntries = observation.entries;
	if (![selectedIdentifiers isKindOfClass:[NSArray class]] ||
		![observedEntries isKindOfClass:[NSArray class]] ||
		selectedIdentifiers.count != observedEntries.count) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_selection_mismatch",
			@"The observation selection and entry facts are not in ordered correspondence.", nil, nil);
		return NO;
	}
	NSMutableSet<NSString *> *seenIdentifiers = [NSMutableSet setWithCapacity:selectedIdentifiers.count];
	for (NSUInteger index = 0; index < selectedIdentifiers.count; index++) {
		id identifierObject = selectedIdentifiers[index];
		id entryObject = observedEntries[index];
		if (![identifierObject isKindOfClass:[NSString class]] ||
			((NSString *)identifierObject).length == 0 ||
			![entryObject isKindOfClass:[MADVerifiedResultEntryObservation class]]) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_selection_mismatch",
				@"The observation selection contains malformed entry facts.", nil, nil);
			return NO;
		}
		NSString *identifier = (NSString *)identifierObject;
		if ([seenIdentifiers containsObject:identifier]) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_selection_mismatch",
				@"The observation selection contains duplicate entry identifiers.", nil, nil);
			return NO;
		}
		[seenIdentifiers addObject:identifier];
		MADVerifiedEntryState *state = entriesByQuery[identifier];
		if (state == nil) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_selection_mismatch",
				@"The observation selection is not part of this verified-result publication.", nil, nil);
			return NO;
		}
		MADVerifiedResultEntryObservation *entry = (MADVerifiedResultEntryObservation *)entryObject;
		if (![entry.queryIdentifier isEqualToString:identifier] ||
			![entry.generation isEqualToString:state.generation]) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_selection_mismatch",
				@"The observation's ordered entry facts do not match its selected identities.", nil, nil);
			return NO;
		}
	}
	if (!live) {
		if (error != NULL) *error = failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"handle_closed",
			@"The verified result handle is closed or invalidated.", nil, nil);
		return NO;
	}
	if (observation.stateEpoch != epoch) {
		if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"observation_stale",
			@"The observation was superseded by a later verified-result state change.", nil, nil);
		return NO;
	}
	return YES;
}

#pragma mark - Cancellation, invalidation and release

- (void)cancelWithError:(NSError *)error {
	MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
	[self markHandleCancelledWithError:error actions:actions];
	MADVerifiedActionScopeEnd(actions);
}

- (void)invalidateWithReason:(NSString *)reason {
	NSError *error = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, reason ?: @"invalidated",
		@"The verified result was invalidated.", nil, nil);
	MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
	[_lock lock];
	if (_invalidated || _closed) {
		[_lock unlock];
		MADVerifiedActionScopeEnd(actions);
		return;
	}
	_invalidated = YES;
	_failureError = error;
	[self bumpStateEpochLocked];
	[_lock unlock];
	[self markAllLeasesInvalidWithError:error actions:actions];
	__weak MADVerifiedResult *weakSelf = self;
	[actions addBlock:^{
		MADVerifiedResult *strongSelf = weakSelf;
		if (strongSelf == nil) return;
		[strongSelf->_lock lock];
		BOOL shouldCleanup = (strongSelf->_invalidated || strongSelf->_closing) &&
			strongSelf->_activeLeases.count == 0 && strongSelf->_activeVerifications == 0 &&
			strongSelf->_pendingConnectionCount == 0;
		[strongSelf->_lock unlock];
		if (shouldCleanup) [strongSelf cleanupResources];
	}];
	MADVerifiedActionScopeEnd(actions);
}

- (BOOL)closeWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self closeWithTimeout:_options.closeTimeout cancellation:nil error:error];
}

- (BOOL)closeWithTimeout:(NSTimeInterval)timeout
			cancellation:(BOOL (^)(void))cancellation
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_lock lock];
	BOOL alreadyFinished = _cleanupFinished;
	BOOL alreadyClosing = _closing;
	if (!_closed) _closing = YES;
	NSError *failure = _failureError;
	[_lock unlock];
	if (alreadyFinished) return YES;
	MADVerifiedPendingActions *actions = MADVerifiedActionScopeBegin();
	if (!alreadyClosing) {
		BOOL shouldInvalidate = NO;
		[_lock lock];
		if (_failureError == nil && !_invalidated) {
			NSError *invalidation = MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"closed",
				@"The verified result handle was closed.", nil, nil);
			_failureError = invalidation;
			failure = invalidation;
			shouldInvalidate = YES;
		}
		[self bumpStateEpochLocked];
		[_lock unlock];
		if (shouldInvalidate) {
			[self markAllLeasesInvalidWithError:(failure ?: MADVerifiedError(MADVerifiedResultErrorInvalidated, nil, @"closed",
				@"The verified result handle was closed.", nil, nil)) actions:actions];
		}
	}
	MADVerifiedActionScopeEnd(actions);
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:(timeout > 0 ? timeout : 0)];
	for (;;) {
		if (cancellation != NULL && cancellation()) {
			if (error != NULL) *error = MADVerifiedCancelledError();
			return NO;
		}
		[_lock lock];
		NSUInteger remaining = _activeLeases.count;
		NSUInteger verifications = _activeVerifications;
		NSUInteger pending = _pendingConnectionCount;
		BOOL finished = _cleanupFinished;
		[_lock unlock];
		if (finished) return YES;
		if (remaining == 0 && verifications == 0 && pending == 0) break;
		if ([deadline timeIntervalSinceNow] <= 0) {
			if (error != NULL) *error = MADVerifiedError(MADVerifiedResultErrorCloseTimedOut, nil, @"close_timed_out",
				@"The verified result could not close because dependent readers remain active.", nil, nil);
			return NO;
		}
		[NSThread sleepForTimeInterval:0.005];
	}
	[self cleanupResources];
	return YES;
}

- (void)cleanupResources {
	BOOL owner = NO;
	for (;;) {
		[_lock lock];
		if (_cleanupFinished) {
			[_lock unlock];
			return;
		}
		if (!_cleanupStarted) {
			_cleanupStarted = YES;
			owner = YES;
			NSArray<MADVerifiedEntryState *> *entries = _orderedEntries;
			NSArray<MADPublicationPin *> *pins = [_pins copy];
			[_pins removeAllObjects];
			NSURL *snapshotDirectory = _snapshotDirectoryURL;
			_snapshotDirectoryURL = nil;
			_reservedMapBytes = 0;
			_peakReservedMapBytes = 0;
			[_lock unlock];
			for (MADVerifiedEntryState *state in entries) {
				[state.verificationLock lock];
				int rowFD = state.rowFD;
				MADVerifiedCloseFD(&rowFD);
				state.rowFD = rowFD;
				int snapshotFD = state.snapshotFD;
				MADVerifiedCloseFD(&snapshotFD);
				state.snapshotFD = snapshotFD;
				state.mapData = nil;
				state.sqliteFilename = nil;
				state.boundDatabaseURL = nil;
				MADPrivateVerifiedReaderClaim *claim = state.readerClaim;
				state.readerClaim = nil;
				[claim releaseClaim];
				[state.verificationLock unlock];
			}
			if (snapshotDirectory != nil) {
				NSFileManager *fileManager = [NSFileManager defaultManager];
				NSArray<NSURL *> *contents = [fileManager contentsOfDirectoryAtURL:snapshotDirectory includingPropertiesForKeys:nil options:0 error:NULL];
				for (NSURL *url in contents) {
					[fileManager removeItemAtURL:url error:NULL];
				}
				[fileManager removeItemAtURL:snapshotDirectory error:NULL];
			}
			for (MADPublicationPin *pin in pins) {
				[pin releasePin];
			}
			[_lock lock];
			_cleanupFinished = YES;
			_closed = YES;
			[self bumpStateEpochLocked];
			[_lock unlock];
			return;
		}
		[_lock unlock];
		(void)owner;
		[NSThread sleepForTimeInterval:0.001];
	}
}

#pragma mark - Open

+ (nullable instancetype)openVerifiedResultInCacheDirectory:(NSURL *)cacheDirectory
												   evidence:(MADVerifiedResultEvidence *)evidence
													options:(MADVerifiedResultOptions *)options
											   cancellation:(BOOL (^)(void))cancellation
													  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (cacheDirectory == nil || evidence == nil) {
		[NSException raise:NSInvalidArgumentException format:@"A cache directory and verification evidence are required."];
	}
	if (error != NULL) *error = nil;
	MADVerifiedResult *handle = [[MADVerifiedResult alloc] init];
	handle->_evidence = evidence;
	handle->_options = options ?: [[MADVerifiedResultOptions alloc] init];
	handle->_cancellation = [cancellation copy];
	handle->_verificationState = MADReceiptV3VerificationStateDiscovered;
	BOOL (^cancel)(void) = handle->_cancellation;
	if (MADVerifiedCancellationRequested(cancel)) {
		if (error != NULL) *error = MADVerifiedCancelledError();
		return nil;
	}
	// Private cache root only; never widen permissions or create a directory.
	if (![MADPrivateStorage managedDirectoryIsPrivateAtURL:cacheDirectory]) {
		if (error) *error = MADVerifiedError(MADVerifiedResultErrorPermission, @"context_incompatible", @"cache_directory_not_private",
			@"The result cache directory is not owner-private; verified reading was refused.", nil, nil);
		return nil;
	}
	NSError *lockError = nil;
	MADPublicationLock *publicationLock = [MADPublicationLock lockForCacheDirectory:cacheDirectory
																		   timeout:handle->_options.lockTimeout
																	  cancellation:cancel
																			 error:&lockError];
	if (publicationLock == nil) {
		if (error) {
			if (MADVerifiedCancellationRequested(cancel) || lockError == nil) *error = MADVerifiedCancelledError();
			else *error = MADVerifiedError(MADVerifiedResultErrorIO, nil, @"publication_lock_failed",
				@"The publication lock could not be acquired.", nil, lockError);
		}
		return nil;
	}
	NSError *openError = nil;
	BOOL lockedOK = NO;
	NSData *receiptData = nil;
	MADReceiptV3Receipt *parsedReceipt = nil;
	NSArray<MADPublicationPin *> *pins = nil;
	NSArray<MADVerifiedEntryState *> *entries = nil;
	NSDictionary *entriesByQueryIdentifier = nil;
	NSDictionary *entriesByGeneration = nil;
	@try {
		NSURL *receiptURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
		NSString *receiptPath = receiptURL.path;
		if (!MADVerifiedPathExistsIncludingSymlink(receiptPath)) {
			openError = MADVerifiedError(MADVerifiedResultErrorReceiptUnavailable, @"incomplete_publication", @"receipt_missing",
				@"The result has no publication receipt.", nil, nil);
			lockedOK = NO;
		} else {
			@try {
				NSError *storageError = nil;
				if (![MADPrivateStorage validateManagedFileAtURL:receiptURL error:&storageError]) {
					openError = MADVerifiedErrorForStorage(storageError, @"receipt_unavailable",
						@"The publication receipt is missing or not owner-private.");
				} else {
					MADVerifiedFileIdentity identity;
					int fd = -1;
					if (!MADVerifiedOpenVerifiedFileReadOnly(receiptURL, @"receipt", &identity, &fd, &openError)) {
						// error set
					} else {
						@try {
							if (identity.size == 0 || identity.size > MADVerifiedMaximumReceiptBytes) {
								openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"malformed_receipt", @"receipt_size_invalid",
									@"The publication receipt has an invalid size.", nil, nil);
							} else {
								NSData *data = nil;
								if (!MADVerifiedReadDescriptorBytes(fd, identity.size, cancel, &data, &openError)) {
									// error set
								} else {
									MADVerifiedFileIdentity after = MADVerifiedIdentityFromFD(fd);
									if (!MADVerifiedFileIdentityEqual(&identity, &after)) {
										openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"inconsistent_metadata", @"receipt_changed_during_read",
											@"The publication receipt changed while it was read.", nil, nil);
									} else {
										receiptData = data;
									}
								}
							}
						} @finally {
							MADVerifiedCloseFD(&fd);
						}
					}
				}
			} @catch (NSException *exception) {
				openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"malformed_receipt", @"receipt_parse_exception",
					@"The publication receipt could not be read.", nil, nil);
			}
			if (openError == nil && receiptData != nil) {
				NSError *parseError = nil;
				parsedReceipt = MADReceiptV3ParseReceipt(receiptData, &parseError);
				if (parsedReceipt == nil) {
					NSString *category = parseError.userInfo[MADReceiptV3FailureCategoryErrorKey];
					NSString *reason = parseError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"invalid_receipt";
					if ([reason isEqualToString:@"unsupported_version"]) {
						int64_t version = 0;
						id tree = MADReceiptV3ParseJSONData(receiptData, NULL);
						if ([tree isKindOfClass:[MADReceiptV3JSONObject class]]) {
							id versionObject = [(MADReceiptV3JSONObject *)tree objectForKey:@"version"];
							if ([versionObject isKindOfClass:[MADReceiptV3JSONNumber class]]) {
								[(MADReceiptV3JSONNumber *)versionObject getCanonicalIntegerValue:&version error:NULL];
							}
						}
						if (version == 1 || version == 2) {
							openError = MADVerifiedError(MADVerifiedResultErrorUnverifiedHistorical, @"unverified_historical", @"legacy_receipt_version",
								@"The cached result uses a legacy receipt version and is not content-verifiable.", nil, parseError);
						} else {
							openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"unsupported_publication", reason,
								@"The publication receipt requires a newer build.", nil, parseError);
						}
					} else if ([category isEqualToString:@"malformed_receipt"]) {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category, reason,
							@"The publication receipt is malformed.", nil, parseError);
					} else if ([category isEqualToString:@"unsupported_publication"]) {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category, reason,
							@"The publication receipt uses an unsupported feature.", nil, parseError);
					} else {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category ?: @"inconsistent_metadata", reason,
							@"The publication receipt metadata is inconsistent.", nil, parseError);
					}
				}
			}
		}
		if (openError == nil && parsedReceipt != nil) {
			MADReceiptV3Receipt *receipt = parsedReceipt;
			if (handle->_options.expectedPublicationId != nil &&
				![receipt.publicationId isEqualToString:handle->_options.expectedPublicationId]) {
				openError = MADVerifiedError(MADVerifiedResultErrorPublicationChanged, nil, @"publication_changed",
					@"The current publication is not the expected publication.", receipt.generation, nil);
			}
			NSArray<MADReceiptV3ResultEntry *> *receiptEntries = [NSMutableArray array];
			NSMutableArray *ordered = [NSMutableArray array];
			NSMutableDictionary *byQuery = [NSMutableDictionary dictionary];
			NSMutableDictionary *byGeneration = [NSMutableDictionary dictionary];
			// Root first, then nodes in the receipt's canonical numeric order.
			NSMutableArray<MADReceiptV3ResultEntry *> *allReceiptEntries = [NSMutableArray array];
			[allReceiptEntries addObject:receipt.rootEntry];
			for (NSString *nodeIdentifier in receipt.nodeQueryIdentifiers) {
				MADReceiptV3ResultEntry *nodeEntry = receipt.nodeEntries[nodeIdentifier];
				if (nodeEntry != nil) [allReceiptEntries addObject:nodeEntry];
			}
			(void)receiptEntries;
			for (MADReceiptV3ResultEntry *receiptEntry in allReceiptEntries) {
				MADVerifiedEntryState *state = [[MADVerifiedEntryState alloc] init];
				state.receiptEntry = receiptEntry;
				state.queryIdentifier = receiptEntry.queryIdentifier;
				state.generation = receiptEntry.generation;
				state.rowURL = [cacheDirectory URLByAppendingPathComponent:receiptEntry.rowFile];
				state.mapURL = [cacheDirectory URLByAppendingPathComponent:receiptEntry.columnMapFile];
				[ordered addObject:state];
				byQuery[state.queryIdentifier] = state;
				byGeneration[state.generation] = state;
			}
			// Expected generations / selection are checked under the same lock as
			// the pin acquisition, so selection and pins name one coherent receipt.
			NSDictionary<NSString *, NSString *> *expectedGenerations = handle->_options.expectedGenerationsByQueryIdentifier;
			for (NSString *identifier in expectedGenerations) {
				MADVerifiedEntryState *state = byQuery[identifier];
				NSString *expectedGeneration = expectedGenerations[identifier];
				if (state == nil || ![state.generation isEqualToString:expectedGeneration]) {
					openError = MADVerifiedError(MADVerifiedResultErrorPublicationChanged, nil, @"expected_generation_not_in_publication",
						@"The requested generation is not part of the current publication.", expectedGeneration, nil);
					break;
				}
			}
			NSArray<NSString *> *selectedIdentifiers = handle->_options.selectedQueryIdentifiers;
			if (selectedIdentifiers.count == 0) selectedIdentifiers = @[@"0"];
			NSMutableSet<NSString *> *selectedSet = [NSMutableSet setWithCapacity:selectedIdentifiers.count];
			if (openError == nil) {
				for (id identifier in selectedIdentifiers) {
					if (![identifier isKindOfClass:[NSString class]] || byQuery[identifier] == nil) {
						openError = MADVerifiedError(MADVerifiedResultErrorInvalidRequest, nil, @"selected_entry_not_found",
							@"A selected result entry is not part of the publication.", nil, nil);
						break;
					}
					NSString *canonicalIdentifier = [((NSString *)identifier) copy];
					[selectedSet addObject:canonicalIdentifier];
				}
			}
			if (openError == nil) {
				NSMutableArray<MADPublicationPin *> *acquired = [NSMutableArray array];
				for (MADVerifiedEntryState *state in ordered) {
					NSError *pinError = nil;
					MADPublicationPin *pin = [MADPublicationPin pinGeneration:state.generation
															   inCacheDirectory:cacheDirectory
																  alreadyLocked:YES
																		  error:&pinError];
					if (pin == nil) {
						openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"incomplete_publication", @"pin_failed",
							@"The publication generation could not be pinned for verified reading.", state.generation, pinError);
						for (MADPublicationPin *prior in acquired) [prior releasePin];
						[acquired removeAllObjects];
						break;
					}
					[acquired addObject:pin];
				}
				if (openError == nil) {
					pins = [acquired copy];
					entries = [ordered copy];
					entriesByQueryIdentifier = [byQuery copy];
					entriesByGeneration = [byGeneration copy];
					handle->_selectedQueryIdentifiers = [selectedSet copy];
					NSMutableArray<NSString *> *selectedOrdered = [NSMutableArray arrayWithCapacity:selectedSet.count];
					for (MADVerifiedEntryState *orderedState in ordered) {
						if ([selectedSet containsObject:orderedState.queryIdentifier]) {
							[selectedOrdered addObject:[orderedState.queryIdentifier copy]];
						}
					}
					handle->_selectedOrderedQueryIdentifiers = [selectedOrdered copy];
					lockedOK = YES;
				}
			}
			if (lockedOK) {
				handle->_publicationId = [receipt.publicationId copy];
				handle->_receiptData = [receiptData copy];
				handle->_rootGeneration = [receipt.generation copy];
				handle->_metadataSha256 = [receipt.metadataSha256 copy];
				handle->_receipt = receipt;
				handle->_orderedEntries = entries;
				handle->_entriesByQueryIdentifier = entriesByQueryIdentifier;
				handle->_entriesByGeneration = entriesByGeneration;
				handle->_pins = [pins mutableCopy];
			}
		}
	} @finally {
		[publicationLock unlock];
	}
	if (!lockedOK || openError != nil) {
		if (error != NULL) *error = openError ?: MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, @"incomplete_publication", @"publication_selection_failed",
			@"The publication could not be selected.", nil, nil);
		[handle cleanupResources];
		return nil;
	}
	BOOL metadataOnly = (handle->_options.verificationDepth == MADVerifiedResultVerificationDepthMetadataOnly);
	// ---- Expensive verification outside the publication lock ----
	// Verify every retained map exactly (small, bounded) from safe descriptors.
	// Reserve checked map-budget bytes before allocation/retention; unselected
	// entries are verified transiently and their buffers released immediately.
	NSMutableDictionary<NSString *, MADReceiptV3MapObservation *> *observations = [NSMutableDictionary dictionary];
	uint64_t mapBytesVerified = 0;
	NSArray<NSString *> *selectedIdentifiers = [handle->_selectedQueryIdentifiers allObjects];
	NSSet<NSString *> *selectedSet = [NSSet setWithArray:(selectedIdentifiers ?: @[])];
	for (MADVerifiedEntryState *state in entries) {
		if (MADVerifiedCancellationRequested(cancel)) {
			openError = MADVerifiedCancelledError();
			break;
		}
		uint64_t declaredMapBytes = state.receiptEntry.integrity.columnMapBytes;
		if (declaredMapBytes > MADVerifiedMaximumColumnMapBytesValue()) {
			openError = MADVerifiedError(MADVerifiedResultErrorUnsupportedPublication, @"unsupported_publication", @"column_map_too_large",
				@"The retained column map is too large for this build.", state.generation, nil);
			break;
		}
		NSError *budgetError = nil;
		if (![handle reserveMapBytes:declaredMapBytes error:&budgetError]) {
			openError = budgetError;
			break;
		}
		BOOL keepMap = [selectedSet containsObject:state.queryIdentifier];
		BOOL verifiedOK = NO;
		@autoreleasepool {
			NSData *mapData = nil;
			MADReceiptV3MapObservation *observation = nil;
			NSError *mapError = nil;
			if (MADVerifiedVerifyMapFile(state.mapURL, state.receiptEntry, cancel, &mapData, &observation, &mapBytesVerified, &mapError)) {
				observations[state.generation] = observation;
				state.observedColumnMapSha256 = observation.observedColumnMapSha256;
				state.observedColumnMapBytes = (uint64_t)observation.observedColumnMapBytes.unsignedLongLongValue;
				if (keepMap) state.mapData = mapData;
				verifiedOK = YES;
			} else {
				openError = mapError ?: MADVerifiedError(MADVerifiedResultErrorIO, nil, @"column_map_verify_failed",
					@"The retained column map could not be verified.", state.generation, nil);
				if (MADVerifiedErrorIsCancellation(openError)) openError = MADVerifiedCancelledError();
			}
		}
		if (!verifiedOK) {
			[handle releaseMapBytes:declaredMapBytes];
			break;
		}
		if (!keepMap) {
			[handle releaseMapBytes:declaredMapBytes];
		}
	}
	if (openError == nil) {
		MADReceiptV3Expectations *expectations = [[MADReceiptV3Expectations alloc]
			initWithExecutionDefinitionDigest:evidence.executionDefinitionDigest
						executionContextKeyId:evidence.executionContextKeyId
					 executionContextBinding:evidence.executionContextBinding
							   expectedSources:evidence.expectedSources
					  requiredNodeIdentifiers:evidence.requiredNodeIdentifiers
							parameterDeclared:evidence.parameterDeclared
				   parameterDeclarationDigest:evidence.parameterDeclarationDigest
				   parameterValueFingerprint:evidence.parameterValueFingerprint
							 mapObservations:observations
					   auxiliaryStableMapMarker:nil
					  currentDocumentRevision:evidence.currentDocumentRevisionSha256];
		MADReceiptV3ValidationResult *validation = nil;
		NSError *validationError = nil;
		BOOL valid = MADReceiptV3ValidateReceipt(receiptData, expectations, &validation, &validationError);
		if (!valid) {
			NSString *category = validation.failureCategoryToken ?: validationError.userInfo[MADReceiptV3FailureCategoryErrorKey];
			NSString *reason = validation.reasonToken ?: validationError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"metadata_validation_failed";
			switch (validation.verificationState) {
				case MADReceiptV3VerificationStateVerificationEvidenceUnavailable: {
					NSString *evidenceReason = validation.reasonToken ?: @"verification_evidence_unavailable";
					openError = MADVerifiedError(MADVerifiedResultErrorVerificationEvidenceUnavailable, nil, evidenceReason,
						@"Required independent verification evidence is unavailable.", nil, validationError);
					break;
				}
				case MADReceiptV3VerificationStateDefinitionIncompatible:
					openError = MADVerifiedError(MADVerifiedResultErrorDefinitionIncompatible, @"definition_incompatible", reason,
						@"The publication was produced for a different execution definition.", nil, validationError);
					break;
				case MADReceiptV3VerificationStateContextIncompatible:
					openError = MADVerifiedError(MADVerifiedResultErrorContextIncompatible, @"context_incompatible", reason,
						@"The publication was produced in a different execution context.", nil, validationError);
					break;
				default:
					openError = MADVerifiedError(MADVerifiedResultErrorReceiptInvalid, category ?: @"inconsistent_metadata", reason,
						@"The publication receipt failed metadata validation.", nil, validationError);
					break;
			}
		} else {
			handle->_metadataValidated = YES;
			handle->_wholePublicationMapsVerified = YES;
			handle->_warnings = validation.warnings ?: @[];
			handle->_checkedFacts = validation.checkedFacts;
			handle->_totalMapBytesVerified = mapBytesVerified;
			handle->_verificationState = MADReceiptV3VerificationStateContentUnchecked;
		}
	}
	if (openError == nil && !metadataOnly) {
		// Content-verify selected entries (large row files) outside the lock.
		for (MADVerifiedEntryState *state in entries) {
			if (![handle->_selectedQueryIdentifiers containsObject:state.queryIdentifier]) continue;
			if (MADVerifiedCancellationRequested(cancel)) {
				openError = MADVerifiedCancelledError();
				break;
			}
			if (![handle verifyEntryState:state fresh:NO operationCancellation:nil error:&openError]) break;
		}
	}
	// Revalidate before exposing the handle: selected descriptors must still match
	// their captured identity and the pins must still be held.  Metadata-only
	// handles have not opened row descriptors yet.
	if (openError == nil && !metadataOnly) {
		if (MADVerifiedCancellationRequested(cancel)) {
			openError = MADVerifiedCancelledError();
		} else {
			for (MADVerifiedEntryState *state in entries) {
				if (![handle->_selectedQueryIdentifiers containsObject:state.queryIdentifier]) continue;
				[state.verificationLock lock];
				int fd = (state.rowAdapter == MADVerifiedResultAdapterDescriptorPath) ? state.rowFD : state.snapshotFD;
				MADVerifiedFileIdentity expected = (state.rowAdapter == MADVerifiedResultAdapterDescriptorPath) ? state.rowIdentity : state.snapshotIdentity;
				MADVerifiedFileIdentity current = fd >= 0 ? MADVerifiedIdentityFromFD(fd) : expected;
				BOOL match = fd >= 0 && MADVerifiedFileIdentityEqual(&expected, &current);
				[state.verificationLock unlock];
				if (!match) {
					openError = MADVerifiedError(MADVerifiedResultErrorContentDigestMismatch, @"content_digest_mismatch", @"row_file_identity_changed",
						@"The verified row database changed before the handle could be exposed.", state.generation, nil);
					break;
				}
			}
		}
	}
	if (openError == nil) {
		for (MADPublicationPin *pin in pins) {
			if (pin.markerPath.length > 0 && ![[NSFileManager defaultManager] fileExistsAtPath:pin.markerPath]) {
				openError = MADVerifiedError(MADVerifiedResultErrorPublicationChanged, @"incomplete_publication", @"pin_lost",
					@"The publication pin was lost before the handle could be exposed.", pin.generation, nil);
				break;
			}
		}
	}
	if (openError != nil) {
		if (error != NULL) *error = openError;
		[handle cleanupResources];
		return nil;
	}
	[handle->_lock lock];
	if (!metadataOnly) handle->_verificationState = MADReceiptV3VerificationStateContentVerified;
	[handle->_lock unlock];
	return handle;
}

@end
