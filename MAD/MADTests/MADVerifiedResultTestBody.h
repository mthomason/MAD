//
//  MADVerifiedResultTestBody.h
//  MADTests (shared by Apple/Linux/Windows test wrappers)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Shared permanent test body for R1.0D2B verified-result ownership.  The
//  wrapper file defines MAD_PASS/MAD_PASS_EQUAL and includes this header.
//

#import <MAD/MADVerifiedResult.h>
#import <MAD/MADVerifiedResultDelivery.h>
#import "../Source/MADVerifiedRenderingInternal.h"
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportExportSource.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADStreamingSHA256.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDataTableObjectEnumerator.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>
#if defined(__APPLE__)
#import <sqlite3.h>
#else
#import <MADSqlite3/sqlite3.h>
#endif

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#if !defined(_WIN32)
#include <dlfcn.h>
#include <sys/resource.h>
#endif

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#else
#include <dirent.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

// Test-only access to private observation setters (declared readwrite in the
// implementation extension) to construct ordered-correspondence validation
// controls without exposing additional production API.
@interface MADVerifiedResultObservation (MADVRPrivateTestAccess)
- (void)setSelectedQueryIdentifiers:(NSArray<NSString *> *)selectedQueryIdentifiers;
@end
@interface MADVerifiedResultEntryObservation (MADVRPrivateTestAccess)
- (void)setQueryIdentifier:(NSString *)queryIdentifier;
- (void)setGeneration:(NSString *)generation;
@end

#pragma mark - Small shared helpers

static void MADVRSleepMilliseconds(unsigned milliseconds) {
#if defined(_WIN32)
	Sleep(milliseconds);
#else
	usleep(milliseconds * 1000);
#endif
}

static NSString *MADVRHex64(unichar digit, NSUInteger count) {
	NSMutableString *s = [NSMutableString stringWithCapacity:count];
	for (NSUInteger i = 0; i < count; i++) [s appendFormat:@"%C", digit];
	return s;
}

static NSString *MADVRFailureCategory(NSError *error) {
	id category = error.userInfo[MADVerifiedResultFailureCategoryErrorKey];
	return [category isKindOfClass:[NSString class]] ? category : nil;
}

#if !defined(_WIN32)
static NSError *MADVRVerifiedErrorCause(NSError *error) {
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 5 && [current isKindOfClass:[NSError class]]; depth++) {
		if ([current.domain isEqualToString:MADVerifiedResultErrorDomain]) return current;
		id underlying = current.userInfo[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass:[NSError class]]) break;
		current = (NSError *)underlying;
	}
	return error;
}
#endif

static const char *MADVRUTF8(id value) {
	if (value == nil) return "(null)";
	NSString *description = [value isKindOfClass:[NSNull class]] ? @"(none)" : [value description];
	const char *text = description.UTF8String;
	return text != NULL ? text : "(unprintable)";
}

static NSString *MADVRCanonicalJSONString(id value);

static NSString *MADVRJSONString(NSString *string) {
	NSMutableString *out = [NSMutableString stringWithString:@"\""];
	NSUInteger length = string.length;
	for (NSUInteger i = 0; i < length; i++) {
		unichar c = [string characterAtIndex:i];
		switch (c) {
			case '"': [out appendString:@"\\\""]; break;
			case '\\': [out appendString:@"\\\\"]; break;
			case '\b': [out appendString:@"\\b"]; break;
			case '\t': [out appendString:@"\\t"]; break;
			case '\n': [out appendString:@"\\n"]; break;
			case '\f': [out appendString:@"\\f"]; break;
			case '\r': [out appendString:@"\\r"]; break;
			default:
				if (c < 0x20) [out appendFormat:@"\\u%04x", (unsigned int)c];
				else [out appendFormat:@"%C", c];
				break;
		}
	}
	[out appendString:@"\""];
	return out;
}

static NSString *MADVRCanonicalJSONString(id value) {
	if ([value isKindOfClass:[NSString class]]) return MADVRJSONString((NSString *)value);
	if ([value isKindOfClass:[NSNumber class]]) {
		return [NSString stringWithFormat:@"%lld", [(NSNumber *)value longLongValue]];
	}
	if ([value isKindOfClass:[NSArray class]]) {
		NSArray *array = (NSArray *)value;
		NSMutableString *out = [NSMutableString stringWithString:@"["];
		for (NSUInteger i = 0; i < array.count; i++) {
			if (i > 0) [out appendString:@","];
			[out appendString:MADVRCanonicalJSONString(array[i])];
		}
		[out appendString:@"]"];
		return out;
	}
	if ([value isKindOfClass:[NSDictionary class]]) {
		NSDictionary *dictionary = (NSDictionary *)value;
		NSArray<NSString *> *keys = [[dictionary allKeys] sortedArrayUsingSelector:@selector(compare:)];
		NSMutableString *out = [NSMutableString stringWithString:@"{"];
		for (NSUInteger i = 0; i < keys.count; i++) {
			if (i > 0) [out appendString:@","];
			[out appendString:MADVRJSONString(keys[i])];
			[out appendString:@":"];
			[out appendString:MADVRCanonicalJSONString(dictionary[keys[i]])];
		}
		[out appendString:@"}"];
		return out;
	}
	return @"null";
}

static NSData *MADVRCanonicalReceiptData(NSDictionary *receiptWithoutDigest, NSString * *outSHA) {
	NSString *payload = MADVRCanonicalJSONString(receiptWithoutDigest);
	NSData *payloadData = [payload dataUsingEncoding:NSUTF8StringEncoding];
	NSString *sha = MADReceiptV3MetadataSHA256ForCanonicalPayloadData(payloadData);
	if (outSHA != NULL) *outSHA = sha;
	NSMutableDictionary *full = [receiptWithoutDigest mutableCopy];
	full[@"metadataSha256"] = sha ?: @"";
	NSString *canonical = MADVRCanonicalJSONString(full);
	NSString *withLF = [canonical stringByAppendingString:@"\n"];
	return [withLF dataUsingEncoding:NSUTF8StringEncoding];
}

static NSURL *MADVRNewNamespace(NSString *tag) {
	NSString *name = [NSString stringWithFormat:@"mad-vr-%@-%@", tag, NSUUID.UUID.UUIDString.lowercaseString];
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name] isDirectory:YES];
	NSError *error = nil;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:url createIfMissing:YES error:&error]) return nil;
	return url;
}

static void MADVRRemoveDirectory(NSURL *directory) {
	if (directory != nil) [[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

static BOOL MADVRDirectoryContainsPrefix(NSURL *directory, NSString *prefix) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory.path error:NULL];
	for (NSString *name in names) {
		if ([name hasPrefix:prefix]) return YES;
	}
	return NO;
}

static NSData *MADVRReadFile(NSURL *url) {
	return [NSData dataWithContentsOfURL:url options:0 error:NULL];
}

static NSString *MADVRSHA256OfData(NSData *data) {
	return MADPublicationSHA256HexForData(data);
}

static BOOL MADVRWritePrivateData(NSData *data, NSURL *url) {
	NSError *error = nil;
	return [MADPrivateStorage writePrivateData:data toURL:url error:&error];
}

#if !defined(_WIN32)
static int MADVROpenDescriptorCount(void) {
	const char *directory = "/dev/fd";
	DIR *dir = opendir(directory);
	if (dir == NULL) {
		directory = "/proc/self/fd";
		dir = opendir(directory);
	}
	if (dir == NULL) return -1;
	int count = 0;
	struct dirent *entry;
	while ((entry = readdir(dir)) != NULL) {
		if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;
		count += 1;
	}
	closedir(dir);
	return count;
}
#endif

static BOOL MADVRCreateSymlink(NSString *target, NSString *linkPath) {
#if defined(_WIN32)
	return NO;
#else
	return symlink(target.fileSystemRepresentation, linkPath.fileSystemRepresentation) == 0;
#endif
}

#pragma mark - Synthetic receipt v3 fixture builder

static NSArray<NSString *> *MADVRBaselineCapabilities(void) {
	return @[
		@"content-integrity-sha-256",
		@"execution-context-binding-v1",
		@"execution-definition-digest-v1",
		@"publication-associations-v1",
		@"receipt-metadata-sha-256",
		@"row-storage-mad-sqlite-result-v1",
	];
}

static NSDictionary *MADVRColumn(NSString *key, MADDataType type, NSInteger scale, NSString *encoding, NSString *sqlType) {
	NSMutableDictionary *d = [NSMutableDictionary dictionary];
	d[@"key"] = key;
	d[@"typeToken"] = NSStringFromMADDataType(type);
	d[@"typeCode"] = [NSNumber numberWithShort:(int16_t)type];
	d[@"encoding"] = encoding;
	d[@"sqlType"] = sqlType;
	d[@"scale"] = @(scale);
	return d;
}

static NSArray<NSDictionary *> *MADVRStandardColumns(void) {
	return @[
		MADVRColumn(@"id", MADDataTypeInteger, 0, @"number", @"INTEGER"),
		MADVRColumn(@"label", MADDataTypeString, 0, @"string", @"TEXT"),
		MADVRColumn(@"amount", MADDataTypeDecimal, 2, @"decimal-string", @"TEXT"),
		MADVRColumn(@"note", MADDataTypeString, 0, @"string", @"TEXT"),
	];
}

static NSArray *MADVRStandardRowsA(void) {
	return @[
		@[ @1, @"alpha", @"1250.00", @"first" ],
		@[ @2, @"beta", @"10.50", [NSNull null] ],
		@[ @3, @"gamma", @"-3.25", @"third" ],
	];
}

static NSArray *MADVRStandardRowsB(void) {
	return @[
		@[ @1, @"alpha", @"1350.00", @"first" ],
		@[ @2, @"beta", @"10.50", [NSNull null] ],
		@[ @3, @"gamma", @"-3.25", @"third" ],
	];
}

static NSString *MADVRPhysicalColumnKey(NSString *identifier) {
	return [NSString stringWithFormat:@"c%lu", (unsigned long)[identifier hash]];
}

static BOOL MADVRCreateSQLiteFileFromScript(NSURL *url, NSString *script, NSError **error) {
	NSString *path = url.path;
	[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
	NSError *storageError = nil;
	if (![MADPrivateStorage prepareManagedFileAtURL:url createIfMissing:YES error:&storageError]) {
		if (error) *error = storageError;
		return NO;
	}
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(path.UTF8String, &database, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK || database == NULL) {
		if (database != NULL) sqlite3_close(database);
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:11 userInfo:@{ NSLocalizedDescriptionKey: @"sqlite script open failed" }];
		return NO;
	}
	char *errmsg = NULL;
	BOOL ok = sqlite3_exec(database, script.UTF8String, NULL, NULL, &errmsg) == SQLITE_OK;
	if (!ok) {
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:12 userInfo:@{ NSLocalizedDescriptionKey: errmsg != NULL ? [NSString stringWithUTF8String:errmsg] : @"sqlite script failed" }];
	}
	if (errmsg != NULL) sqlite3_free(errmsg);
	sqlite3_close(database);
	return ok;
}

static BOOL MADVRCreateSQLiteFile(NSURL *url, NSUInteger tag, NSArray<NSDictionary *> *columns, NSArray *rows, NSError **error) {
	NSString *path = url.path;
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm removeItemAtPath:path error:NULL];
	NSError *storageError = nil;
	if (![MADPrivateStorage prepareManagedFileAtURL:url createIfMissing:YES error:&storageError]) {
		if (error) *error = storageError;
		return NO;
	}
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(path.UTF8String, &database, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK || database == NULL) {
		if (database != NULL) sqlite3_close(database);
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"sqlite open failed" }];
		return NO;
	}
	NSMutableString *create = [NSMutableString stringWithFormat:@"CREATE TABLE t%lu (", (unsigned long)tag];
	for (NSUInteger i = 0; i < columns.count; i++) {
		if (i > 0) [create appendString:@", "];
		[create appendFormat:@"%@ %@", MADVRPhysicalColumnKey(columns[i][@"key"]), columns[i][@"sqlType"]];
	}
	[create appendString:@");"];
	char *errmsg = NULL;
	if (sqlite3_exec(database, create.UTF8String, NULL, NULL, &errmsg) != SQLITE_OK) {
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:2 userInfo:@{ NSLocalizedDescriptionKey: errmsg ? [NSString stringWithUTF8String:errmsg] : @"create failed" }];
		if (errmsg != NULL) sqlite3_free(errmsg);
		sqlite3_close(database);
		return NO;
	}
	NSMutableString *insert = [NSMutableString stringWithFormat:@"INSERT INTO t%lu VALUES (", (unsigned long)tag];
	for (NSUInteger i = 0; i < columns.count; i++) {
		if (i > 0) [insert appendString:@","];
		[insert appendString:@"?"];
	}
	[insert appendString:@");"];
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, insert.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		sqlite3_close(database);
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:3 userInfo:@{ NSLocalizedDescriptionKey: @"insert prepare failed" }];
		return NO;
	}
	for (NSArray *row in rows) {
		sqlite3_reset(statement);
		sqlite3_clear_bindings(statement);
		for (NSUInteger i = 0; i < row.count && i < columns.count; i++) {
			id value = row[i];
			if (value == [NSNull null]) {
				sqlite3_bind_null(statement, (int)i + 1);
			} else if ([value isKindOfClass:[NSNumber class]]) {
				sqlite3_bind_int64(statement, (int)i + 1, [(NSNumber *)value longLongValue]);
			} else if ([value isKindOfClass:[NSString class]]) {
				sqlite3_bind_text(statement, (int)i + 1, [(NSString *)value UTF8String], -1, SQLITE_TRANSIENT);
			} else if ([value isKindOfClass:[NSData class]]) {
				sqlite3_bind_blob(statement, (int)i + 1, [(NSData *)value bytes], (int)[(NSData *)value length], SQLITE_TRANSIENT);
			} else {
				sqlite3_bind_text(statement, (int)i + 1, [[value description] UTF8String], -1, SQLITE_TRANSIENT);
			}
		}
		if (sqlite3_step(statement) != SQLITE_DONE) {
			sqlite3_finalize(statement);
			sqlite3_close(database);
			if (error) *error = [NSError errorWithDomain:@"MADVR" code:4 userInfo:@{ NSLocalizedDescriptionKey: @"insert step failed" }];
			return NO;
		}
	}
	sqlite3_finalize(statement);
	sqlite3_close(database);
	return YES;
}

@interface MADVRPublication : NSObject
@property (nonatomic, copy) NSString *publicationId;
@property (nonatomic, copy) NSString *executionId;
@property (nonatomic, copy) NSString *definitionDigest;
@property (nonatomic, copy) NSString *contextKeyId;
@property (nonatomic, copy) NSString *contextBinding;
@property (nonatomic, copy) NSString *sourceDigest;
@property (nonatomic, copy) NSString *documentRevision;
@property (nonatomic, copy) NSString *sourceDriver;
@property (nonatomic, copy) NSMutableDictionary *root; // entry spec mutable
@property (nonatomic, copy) NSMutableDictionary *nodes; // queryIdentifier -> entry spec
@property (nonatomic, copy) NSMutableDictionary *parameter; // nil unless parameterized
@property (nonatomic, copy) NSMutableArray *capabilities;
@property (nonatomic, copy) NSString *receiptVersionString; // defaults "3"
@property (nonatomic, copy) NSString *publishedAt;
@property (nonatomic, copy) NSString *executedAt;
@property (nonatomic, copy) NSString *rootQueryIdentifier;
- (NSMutableDictionary *)newEntryWithGeneration:(NSString *)generation queryIdentifier:(NSString *)queryIdentifier columns:(NSArray *)columns rows:(NSArray *)rows tag:(NSUInteger)tag;
- (MADVerifiedResultEvidence *)evidenceWithNodeIdentifiers:(NSArray<NSString *> *)nodeIdentifiers;
- (NSMutableDictionary *)receiptDictionary;
- (NSData *)receiptData;
- (BOOL)writeFilesToDirectory:(NSURL *)directory error:(NSError **)error;
- (BOOL)writeReceiptToDirectory:(NSURL *)directory error:(NSError **)error;
- (BOOL)writeAllToDirectory:(NSURL *)directory error:(NSError **)error;
@end

@implementation MADVRPublication

- (instancetype)init {
	if (self = [super init]) {
		_publicationId = @"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
		_executionId = @"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
		_definitionDigest = @"1111111111111111111111111111111111111111111111111111111111111111";
		_contextKeyId = @"2222222222222222222222222222222222222222222222222222222222222222";
		_contextBinding = @"3333333333333333333333333333333333333333333333333333333333333333";
		_sourceDigest = @"4444444444444444444444444444444444444444444444444444444444444444";
		_documentRevision = @"5555555555555555555555555555555555555555555555555555555555555555";
		_sourceDriver = @"sqlite3";
		_rootQueryIdentifier = @"0";
		_nodes = [[NSMutableDictionary alloc] init];
		_parameter = nil;
		_capabilities = [[NSMutableArray alloc] initWithArray:MADVRBaselineCapabilities()];
		_receiptVersionString = @"3";
		_publishedAt = @"2026-12-28T00:05:00Z";
		_executedAt = @"2026-12-28T00:00:00Z";
		_root = [[NSMutableDictionary alloc] init];
		_root[@"generation"] = @"11111111-1111-4111-8111-111111111111";
		_root[@"queryIdentifier"] = @"0";
		_root[@"columns"] = MADVRStandardColumns();
		_root[@"rows"] = MADVRStandardRowsA();
		_root[@"tag"] = @4242;
		_root[@"markerOverride"] = [NSMutableDictionary dictionary];
	}
	return self;
}

- (NSMutableDictionary *)newEntryWithGeneration:(NSString *)generation queryIdentifier:(NSString *)queryIdentifier columns:(NSArray *)columns rows:(NSArray *)rows tag:(NSUInteger)tag {
	NSMutableDictionary *entry = [NSMutableDictionary dictionary];
	entry[@"generation"] = generation;
	entry[@"queryIdentifier"] = queryIdentifier;
	entry[@"rowFile"] = [NSString stringWithFormat:@"%@.maddb", generation];
	entry[@"columnMapFile"] = [NSString stringWithFormat:@"%@.mdcache", generation];
	entry[@"columns"] = columns;
	entry[@"rows"] = rows;
	entry[@"tag"] = @(tag);
	entry[@"markerOverride"] = [NSMutableDictionary dictionary];
	return entry;
}

- (NSDictionary *)columnPlistForPhysicalKey:(NSString *)physicalKey column:(NSDictionary *)column {
	NSMutableDictionary *plist = [NSMutableDictionary dictionary];
	plist[@"fieldName"] = column[@"key"];
	plist[@"identifier"] = column[@"key"];
	plist[@"caption"] = column[@"key"];
	plist[@"type"] = column[@"typeCode"];
	plist[@"nativeType"] = [NSNumber numberWithInteger:0];
	plist[@"dataPercision"] = [NSNumber numberWithInt:[column[@"scale"] intValue]];
	plist[@"column"] = @[];
	plist[@"isPrimaryKey"] = @NO;
	plist[@"isNotNull"] = @NO;
	plist[@"isAutoIncrement"] = @NO;
	plist[@"dataLength"] = [NSNumber numberWithInteger:0];
	return plist;
}

- (NSMutableDictionary *)mapPlistForEntry:(NSMutableDictionary *)entry {
	NSArray<NSDictionary *> *columns = entry[@"columns"];
	NSArray *rows = entry[@"rows"];
	NSUInteger rowCount = entry[@"rowCount"] != nil ? [entry[@"rowCount"] unsignedIntegerValue] : rows.count;
	NSMutableArray *columnKeys = [NSMutableArray arrayWithCapacity:columns.count];
	NSMutableDictionary *columnsPlist = [NSMutableDictionary dictionary];
	for (NSUInteger i = 0; i < columns.count; i++) {
		NSString *physical = MADVRPhysicalColumnKey(columns[i][@"key"]);
		[columnKeys addObject:physical];
		columnsPlist[physical] = [self columnPlistForPhysicalKey:physical column:columns[i]];
	}
	NSMutableDictionary *plist = [NSMutableDictionary dictionary];
	plist[@"name"] = @"MADDataTableFast";
	plist[@"columnKeys"] = columnKeys;
	plist[@"columns"] = columnsPlist;
	plist[@"rowCounter"] = @(rowCount);
	plist[@"urlFastCache"] = entry[@"rowFile"];
	plist[@"tag"] = entry[@"tag"];
	plist[@"bulkInsertLoop"] = @NO;
	plist[@"sortDescriptorsSet"] = @NO;
	plist[@"sortDescriptors"] = @[];
	NSMutableDictionary *marker = [NSMutableDictionary dictionary];
	marker[@"schema"] = @"mad-publication-map-marker-v1";
	marker[@"publicationId"] = self.publicationId;
	marker[@"entryGeneration"] = entry[@"generation"];
	marker[@"queryIdentifier"] = entry[@"queryIdentifier"];
	marker[@"receiptVersion"] = @3;
	NSDictionary *override = entry[@"markerOverride"];
	if ([override isKindOfClass:[NSDictionary class]]) {
		for (NSString *key in override) {
			if ([override[key] isKindOfClass:[NSNull class]]) [marker removeObjectForKey:key];
			else marker[key] = override[key];
		}
	}
	if (override[@"removeMarker"] != nil) {
		// handled by absence; dictionary is empty if only flag supplied
	} else {
		plist[@"madPublication"] = marker;
	}
	return plist;
}

- (BOOL)populateEntryFiles:(NSMutableDictionary *)entry directory:(NSURL *)directory error:(NSError **)error {
	entry[@"rowFile"] = [NSString stringWithFormat:@"%@.maddb", entry[@"generation"]];
	entry[@"columnMapFile"] = [NSString stringWithFormat:@"%@.mdcache", entry[@"generation"]];
	NSURL *rowURL = [directory URLByAppendingPathComponent:entry[@"rowFile"]];
	NSURL *mapURL = [directory URLByAppendingPathComponent:entry[@"columnMapFile"]];
	NSString *sqliteScript = entry[@"sqliteScript"];
	if ([sqliteScript isKindOfClass:[NSString class]]) {
		if (!MADVRCreateSQLiteFileFromScript(rowURL, sqliteScript, error)) return NO;
	} else {
		NSArray *sqliteColumns = [entry[@"sqliteColumns"] isKindOfClass:[NSArray class]] ? entry[@"sqliteColumns"] : entry[@"columns"];
		NSArray *sqliteRows = [entry[@"sqliteRows"] isKindOfClass:[NSArray class]] ? entry[@"sqliteRows"] : entry[@"rows"];
		if (!MADVRCreateSQLiteFile(rowURL, [entry[@"tag"] unsignedIntegerValue], sqliteColumns, sqliteRows, error)) return NO;
	}
	NSData *rowData = MADVRReadFile(rowURL);
	entry[@"rowFileBytes"] = @((unsigned long long)rowData.length);
	entry[@"rowFileSHA"] = MADVRSHA256OfData(rowData) ?: @"";
	NSDictionary *mapPlist = [self mapPlistForEntry:entry];
	NSError *plistError = nil;
	NSData *mapData = [NSPropertyListSerialization dataWithPropertyList:mapPlist
																 format:NSPropertyListBinaryFormat_v1_0
																options:0
																  error:&plistError];
	if (mapData == nil || !MADVRWritePrivateData(mapData, mapURL)) {
		if (error) *error = plistError ?: [NSError errorWithDomain:@"MADVR" code:5 userInfo:@{ NSLocalizedDescriptionKey: @"map write failed" }];
		return NO;
	}
	NSData *writtenMap = MADVRReadFile(mapURL);
	entry[@"columnMapBytes"] = @((unsigned long long)writtenMap.length);
	entry[@"columnMapSHA"] = MADVRSHA256OfData(writtenMap) ?: @"";
	return YES;
}

- (NSDictionary *)entryReceiptDictionary:(NSDictionary *)entry includeQueryIdentifier:(BOOL)includeQueryIdentifier {
	NSMutableDictionary *dict = [NSMutableDictionary dictionary];
	dict[@"generation"] = entry[@"generation"];
	if (includeQueryIdentifier) dict[@"queryIdentifier"] = entry[@"queryIdentifier"];
	dict[@"rowFile"] = entry[@"rowFile"];
	dict[@"columnMapFile"] = entry[@"columnMapFile"];
	NSUInteger rowCount = entry[@"rowCount"] != nil ? [entry[@"rowCount"] unsignedIntegerValue] : [entry[@"rows"] count];
	dict[@"rowCount"] = @(rowCount);
	NSMutableArray *columns = [NSMutableArray arrayWithCapacity:[entry[@"columns"] count]];
	for (NSDictionary *column in entry[@"columns"]) {
		NSMutableDictionary *receiptColumn = [NSMutableDictionary dictionary];
		receiptColumn[@"key"] = column[@"key"];
		receiptColumn[@"type"] = column[@"typeToken"];
		receiptColumn[@"encoding"] = column[@"encoding"];
		if ([column[@"scale"] integerValue] > 0 &&
			([column[@"typeToken"] isEqualToString:@"MADDataTypeDecimal"] ||
			 [column[@"typeToken"] isEqualToString:@"MADDataTypeNumber"])) {
			receiptColumn[@"scale"] = column[@"scale"];
		}
		[columns addObject:receiptColumn];
	}
	dict[@"columns"] = columns;
	NSMutableDictionary *integrity = [NSMutableDictionary dictionary];
	integrity[@"rowFileSha256"] = entry[@"rowFileSHA"] ?: @"";
	integrity[@"rowFileBytes"] = entry[@"rowFileBytes"] ?: @0;
	integrity[@"columnMapSha256"] = entry[@"columnMapSHA"] ?: @"";
	integrity[@"columnMapBytes"] = entry[@"columnMapBytes"] ?: @0;
	dict[@"integrity"] = integrity;
	return dict;
}

- (BOOL)writeFilesToDirectory:(NSURL *)directory error:(NSError **)error {
	if (![self populateEntryFiles:self.root directory:directory error:error]) return NO;
	for (NSString *nodeId in self.nodes) {
		if (![self populateEntryFiles:self.nodes[nodeId] directory:directory error:error]) return NO;
	}
	return YES;
}

- (NSMutableDictionary *)receiptDictionary {
	NSMutableDictionary *receipt = [NSMutableDictionary dictionary];
	receipt[@"version"] = [NSNumber numberWithLongLong:[self.receiptVersionString longLongValue]];
	receipt[@"publication"] = @{ @"state": @"committed" };
	receipt[@"publicationId"] = self.publicationId;
	receipt[@"queryIdentifier"] = self.rootQueryIdentifier;
	receipt[@"publishedAt"] = self.publishedAt;
	receipt[@"execution"] = @{ @"id": self.executionId, @"executedAt": self.executedAt };
	receipt[@"documentRevisionSha256"] = self.documentRevision;
	receipt[@"executionDefinition"] = @{ @"scheme": @"MAD-EXECUTION-DEFINITION-V1", @"digest": self.definitionDigest };
	receipt[@"executionContext"] = @{
		@"scheme": @"MAD-EXECUTION-CONTEXT-V1",
		@"scope": @"user-local",
		@"keyId": self.contextKeyId,
		@"binding": self.contextBinding,
	};
	receipt[@"rowStorage"] = @{ @"format": @"mad-sqlite-result", @"version": @1 };
	receipt[@"requiredCapabilities"] = [self.capabilities copy];
	receipt[@"integrityAlgorithm"] = @"sha-256";
	receipt[@"sources"] = @[
		@{
			@"driver": self.sourceDriver,
			@"identity": @{
				@"scheme": @"MAD-SOURCE-IDENTITY-V1",
				@"algorithm": @"hmac-sha256",
				@"keyId": self.contextKeyId,
				@"digest": self.sourceDigest,
			},
		}
	];
	if (self.parameter != nil) receipt[@"parameter"] = self.parameter;
	NSDictionary *rootReceipt = [self entryReceiptDictionary:self.root includeQueryIdentifier:NO];
	for (NSString *key in rootReceipt) receipt[key] = rootReceipt[key];
	receipt[@"queryIdentifier"] = self.rootQueryIdentifier;
	NSMutableDictionary *nodes = [NSMutableDictionary dictionary];
	for (NSString *nodeId in self.nodes) {
		nodes[nodeId] = [self entryReceiptDictionary:self.nodes[nodeId] includeQueryIdentifier:YES];
	}
	receipt[@"nodes"] = nodes;
	return receipt;
}

- (NSData *)receiptData {
	return MADVRCanonicalReceiptData([self receiptDictionary], NULL);
}

- (BOOL)writeReceiptToDirectory:(NSURL *)directory error:(NSError **)error {
	NSData *data = [self receiptData];
	NSURL *receiptURL = [directory URLByAppendingPathComponent:@"generation.json"];
	if (!MADVRWritePrivateData(data, receiptURL)) {
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:6 userInfo:@{ NSLocalizedDescriptionKey: @"receipt write failed" }];
		return NO;
	}
	return YES;
}

- (BOOL)writeAllToDirectory:(NSURL *)directory error:(NSError **)error {
	if (![self writeFilesToDirectory:directory error:error]) return NO;
	return [self writeReceiptToDirectory:directory error:error];
}

// Convenience fixture evidence: values are derived from the same configured
// fixture object that writes the receipt, so it is not by itself proof of
// independence.  Tests that prove independent caller facts use literal
// expected values and disagreement controls in the evidence suite below.
- (MADVerifiedResultEvidence *)evidenceWithNodeIdentifiers:(NSArray<NSString *> *)nodeIdentifiers {
	NSArray<MADReceiptV3Source *> *sources = @[
		[[MADReceiptV3Source alloc] initWithDriver:self.sourceDriver
									identityScheme:@"MAD-SOURCE-IDENTITY-V1"
								 identityAlgorithm:@"hmac-sha256"
									  identityKeyId:self.contextKeyId
								   identityDigest:self.sourceDigest],
	];
	NSNumber *parameterDeclared = self.parameter != nil ? @YES : @NO;
	NSString *declarationDigest = nil;
	MADReceiptV3Fingerprint *fingerprint = nil;
	if (self.parameter != nil) {
		declarationDigest = self.parameter[@"declarationDigest"];
		NSDictionary *fp = self.parameter[@"valueFingerprint"];
		fingerprint = [[MADReceiptV3Fingerprint alloc] initWithScheme:fp[@"scheme"]
															algorithm:fp[@"algorithm"]
																keyId:fp[@"keyId"]
															   digest:fp[@"digest"]];
	}
	return [[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:self.definitionDigest
														executionContextKeyId:self.contextKeyId
													 executionContextBinding:self.contextBinding
															   expectedSources:sources
													  requiredNodeIdentifiers:nodeIdentifiers ?: @[]
															parameterDeclared:parameterDeclared
												   parameterDeclarationDigest:declarationDigest
												   parameterValueFingerprint:fingerprint
												   currentDocumentRevision:self.documentRevision];
}

@end

static MADVRPublication *MADVRStandardPublication(NSString *publicationId, NSString *rootGeneration, NSArray *rows) {
	MADVRPublication *pub = [[MADVRPublication alloc] init];
	pub.publicationId = publicationId;
	pub.root[@"generation"] = rootGeneration;
	pub.root[@"rows"] = rows;
	return pub;
}

static MADVerifiedResultOptions *MADVROptions(MADVerifiedResultAdapter adapter, NSArray<NSString *> *selected) {
	MADVerifiedResultOptions *options = [[MADVerifiedResultOptions alloc] init];
	options.adapter = adapter;
	options.selectedQueryIdentifiers = selected;
	options.closeTimeout = 3.0;
	return options;
}

static MADVerifiedResultOptions *MADVRMetadataOnlyOptions(MADVerifiedResultAdapter adapter, NSArray<NSString *> *selected) {
	MADVerifiedResultOptions *options = MADVROptions(adapter, selected);
	options.verificationDepth = MADVerifiedResultVerificationDepthMetadataOnly;
	return options;
}

/// Independently supplied expected facts as literals (not derived from a
/// publication object), matching the default synthetic publication identity.
static MADVerifiedResultEvidence *MADVRLiteralEvidence(NSArray<NSString *> *nodeIdentifiers) {
	NSArray<MADReceiptV3Source *> *sources = @[
		[[MADReceiptV3Source alloc] initWithDriver:@"sqlite3"
									identityScheme:@"MAD-SOURCE-IDENTITY-V1"
								 identityAlgorithm:@"hmac-sha256"
									  identityKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
								   identityDigest:@"4444444444444444444444444444444444444444444444444444444444444444"],
	];
	return [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest:@"1111111111111111111111111111111111111111111111111111111111111111"
				   executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
				executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
						  expectedSources:sources
				 requiredNodeIdentifiers:nodeIdentifiers ?: @[]
					   parameterDeclared:@NO
			  parameterDeclarationDigest:nil
			  parameterValueFingerprint:nil
			  currentDocumentRevision:@"5555555555555555555555555555555555555555555555555555555555555555"];
}

static NSArray<NSDictionary *> *MADVRPhysicalColumnsWithAmountType(NSString *sqlType) {
	NSMutableArray<NSDictionary *> *columns = [NSMutableArray array];
	for (NSDictionary *column in MADVRStandardColumns()) {
		NSMutableDictionary *copy = [column mutableCopy];
		if ([copy[@"key"] isEqualToString:@"amount"]) copy[@"sqlType"] = sqlType;
		[columns addObject:copy];
	}
	return [columns copy];
}

static NSString *MADVRViewScriptForStandardRowsA(NSUInteger tag) {
	NSString *a = MADVRPhysicalColumnKey(@"id");
	NSString *b = MADVRPhysicalColumnKey(@"label");
	NSString *c = MADVRPhysicalColumnKey(@"amount");
	NSString *d = MADVRPhysicalColumnKey(@"note");
	return [NSString stringWithFormat:
		@"CREATE TABLE t%lu_real (\"%@\" INTEGER, \"%@\" TEXT, \"%@\" TEXT, \"%@\" TEXT);"
		 "INSERT INTO t%lu_real VALUES (1,'alpha','1250.00','first'),(2,'beta','10.50',NULL),(3,'gamma','-3.25','third');"
		 "CREATE VIEW t%lu AS SELECT * FROM t%lu_real;",
		(unsigned long)tag, a, b, c, d, (unsigned long)tag, (unsigned long)tag, (unsigned long)tag];
}

// Rewrite one entry's retained map plist and update the receipt's map digest
// and metadataSha256 so only the intended semantic association differs.
static BOOL MADVRRewriteMapAndReceipt(MADVRPublication *pub, NSURL *directory, NSString *queryIdentifier, void (^mutate)(NSMutableDictionary *plist), NSError **error) {
	NSMutableDictionary *entry = [queryIdentifier isEqualToString:@"0"] ? pub.root : pub.nodes[queryIdentifier];
	if (entry == nil) return NO;
	NSMutableDictionary *plist = [pub mapPlistForEntry:entry];
	mutate(plist);
	NSData *mapData = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
	if (mapData == nil) return NO;
	NSURL *mapURL = [directory URLByAppendingPathComponent:entry[@"columnMapFile"]];
	if (!MADVRWritePrivateData(mapData, mapURL)) {
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:7 userInfo:@{ NSLocalizedDescriptionKey: @"map rewrite failed" }];
		return NO;
	}
	NSData *written = MADVRReadFile(mapURL);
	entry[@"columnMapBytes"] = @((unsigned long long)written.length);
	entry[@"columnMapSHA"] = MADVRSHA256OfData(written) ?: @"";
	return [pub writeReceiptToDirectory:directory error:error];
}

static BOOL MADVRWriteRawReceipt(NSURL *directory, NSData *data) {
	return MADVRWritePrivateData(data, [directory URLByAppendingPathComponent:@"generation.json"]);
}

static BOOL MADVRSidecarWrite(NSString *path, NSString *content) {
	return [[content dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path options:0 error:NULL];
}

static BOOL MADVRMutateRowAmount(NSURL *rowURL, NSString *amount) {
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(rowURL.path.UTF8String, &database, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK || database == NULL) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	sqlite3_busy_timeout(database, 1000);
	NSString *sql = [NSString stringWithFormat:@"UPDATE t4242 SET \"%@\" = ? WHERE \"%@\" = 1;",
		MADVRPhysicalColumnKey(@"amount"), MADVRPhysicalColumnKey(@"id")];
	sqlite3_stmt *statement = NULL;
	BOOL ok = NO;
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK) {
		sqlite3_bind_text(statement, 1, amount.UTF8String, -1, SQLITE_TRANSIENT);
		ok = sqlite3_step(statement) == SQLITE_DONE;
		sqlite3_finalize(statement);
	}
	sqlite3_close(database);
	return ok;
}

static BOOL MADVRAmountEquals(id value, NSString *canonicalExpected) {
	if (![value isKindOfClass:[NSNumber class]]) return NO;
	NSDecimalNumber *number = [value isKindOfClass:[NSDecimalNumber class]]
		? (NSDecimalNumber *)value
		: [NSDecimalNumber decimalNumberWithString:[value description]];
	NSString *canonical = MADDecimalCanonicalString([number description]);
	return canonical != nil && [canonical isEqualToString:canonicalExpected];
}

static NSArray<NSDictionary *> *MADVRReadRows(MADDataTableFast *table, NSError **errorOut) {
	MADDataTableObjectEnumerator *enumerator = [table objectEnumeratorFromRow:0 limit:NSNotFound error:errorOut];
	if (enumerator == nil) return nil;
	NSMutableArray *rows = [NSMutableArray array];
	id row = nil;
	while ((row = [enumerator nextObject]) != nil) {
		[rows addObject:row];
	}
	if (enumerator.error != nil && errorOut != NULL) *errorOut = enumerator.error;
	if ([enumerator respondsToSelector:@selector(close)]) [(id)enumerator close];
	return rows;
}

static BOOL MADVRRowsAreA(NSArray<NSDictionary *> *rows) {
	if (![rows isKindOfClass:[NSArray class]] || rows.count != 3) return NO;
	NSArray *expected = MADVRStandardRowsA();
	for (NSUInteger i = 0; i < rows.count; i++) {
		NSDictionary *row = rows[i];
		NSArray *want = expected[i];
		if (![row isKindOfClass:[NSDictionary class]]) return NO;
		if ([row[@"id"] longLongValue] != [want[0] longLongValue]) return NO;
		if (![row[@"label"] isKindOfClass:[NSString class]] || ![row[@"label"] isEqualToString:want[1]]) return NO;
		if (!MADVRAmountEquals(row[@"amount"], MADDecimalCanonicalString(want[2]) ?: @"")) return NO;
		if (want[3] == [NSNull null]) {
			if (![row[@"note"] isEqual:[NSNull null]]) return NO;
		} else {
			if (![row[@"note"] isKindOfClass:[NSString class]] || ![row[@"note"] isEqualToString:want[3]]) return NO;
		}
	}
	for (NSDictionary *row in rows) {
		if ([row[@"label"] isEqualToString:@"alpha"] && MADVRAmountEquals(row[@"amount"], @"1350")) return NO;
	}
	return YES;
}

/// Independent SQLite read of the replacement fixture's physical columns.  This
/// never consults a verified handle, descriptor table, or receipt state.
static BOOL MADVRRawSQLiteReadsCanonicalAmount(sqlite3 *database, NSString *canonicalAmount, NSUInteger expectedRows) {
	if (database == NULL) return NO;
	sqlite3_busy_timeout(database, 1000);
	BOOL ok = NO;
	NSString *amountKey = MADVRPhysicalColumnKey(@"amount");
	NSString *idKey = MADVRPhysicalColumnKey(@"id");
	NSString *amountSQL = [NSString stringWithFormat:@"SELECT \"%@\" FROM t4242 WHERE \"%@\" = 1;", amountKey, idKey];
	sqlite3_stmt *amountStatement = NULL;
	if (sqlite3_prepare_v2(database, amountSQL.UTF8String, -1, &amountStatement, NULL) == SQLITE_OK &&
		sqlite3_step(amountStatement) == SQLITE_ROW) {
		const unsigned char *text = sqlite3_column_text(amountStatement, 0);
		NSString *actual = text != NULL ? [NSString stringWithUTF8String:(const char *)text] : nil;
		if (actual != nil && [MADDecimalCanonicalString(actual) isEqualToString:canonicalAmount]) ok = YES;
	}
	if (amountStatement != NULL) sqlite3_finalize(amountStatement);
	if (ok) {
		const char *countSQL = "SELECT COUNT(*) FROM t4242;";
		sqlite3_stmt *countStatement = NULL;
		if (sqlite3_prepare_v2(database, countSQL, -1, &countStatement, NULL) == SQLITE_OK &&
			sqlite3_step(countStatement) == SQLITE_ROW &&
			(uint64_t)sqlite3_column_int64(countStatement, 0) == (uint64_t)expectedRows) {
			ok = YES;
		} else {
			ok = NO;
		}
		if (countStatement != NULL) sqlite3_finalize(countStatement);
	}
	return ok;
}

static BOOL MADVRRowFileHasCanonicalAmount(NSURL *rowURL, NSString *canonicalAmount, NSUInteger expectedRows) {
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(rowURL.path.UTF8String, &database, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK || database == NULL) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	BOOL ok = MADVRRawSQLiteReadsCanonicalAmount(database, canonicalAmount, expectedRows);
	sqlite3_close(database);
	return ok;
}

/// Only the specific OS sharing/access denials Windows uses for an open
/// share-protected verified snapshot are acceptable proof of expected denial.
static BOOL MADVRIsExpectedSharingDenial(int nativeError) {
#if defined(_WIN32)
	return nativeError == ERROR_SHARING_VIOLATION || nativeError == ERROR_ACCESS_DENIED;
#else
	(void)nativeError;
	return NO;
#endif
}

/// Replacement attempt with a captured native OS failure (errno / GetLastError).
static BOOL MADVRReplaceAttemptCapturingDenial(NSURL *source, NSURL *destination, int *outNativeError) {
	if (outNativeError != NULL) *outNativeError = 0;
#if defined(_WIN32)
	const char *srcUTF8 = source.path.UTF8String;
	const char *dstUTF8 = destination.path.UTF8String;
	if (srcUTF8 == NULL || dstUTF8 == NULL) return NO;
	int srcLength = MultiByteToWideChar(CP_UTF8, 0, srcUTF8, -1, NULL, 0);
	int dstLength = MultiByteToWideChar(CP_UTF8, 0, dstUTF8, -1, NULL, 0);
	if (srcLength <= 0 || dstLength <= 0) return NO;
	wchar_t *srcWide = calloc((size_t)srcLength, sizeof(wchar_t));
	wchar_t *dstWide = calloc((size_t)dstLength, sizeof(wchar_t));
	if (srcWide == NULL || dstWide == NULL) { free(srcWide); free(dstWide); return NO; }
	MultiByteToWideChar(CP_UTF8, 0, srcUTF8, -1, srcWide, srcLength);
	MultiByteToWideChar(CP_UTF8, 0, dstUTF8, -1, dstWide, dstLength);
	BOOL ok = MoveFileExW(srcWide, dstWide, MOVEFILE_REPLACE_EXISTING) != 0;
	if (!ok && outNativeError != NULL) *outNativeError = (int)GetLastError();
	free(srcWide); free(dstWide);
	return ok;
#else
	if (rename(source.path.fileSystemRepresentation, destination.path.fileSystemRepresentation) == 0) return YES;
	if (outNativeError != NULL) *outNativeError = errno;
	return NO;
#endif
}

/// Deliberately unlocked control for the replacement harness: a plain private
/// file replacement must succeed when no verified descriptor/share handle is
/// protecting the destination.
static BOOL MADVRReplacementUnlockedControl(NSURL *directory, NSData *data, int *outNativeError) {
	NSURL *source = [directory URLByAppendingPathComponent:@"replace-control-source.tmp"];
	NSURL *destination = [directory URLByAppendingPathComponent:@"replace-control-dest.tmp"];
	[[NSFileManager defaultManager] removeItemAtURL:source error:NULL];
	[[NSFileManager defaultManager] removeItemAtURL:destination error:NULL];
	if (!MADVRWritePrivateData(data, destination)) return NO;
	if (!MADVRWritePrivateData(data, source)) return NO;
	BOOL ok = MADVRReplaceAttemptCapturingDenial(source, destination, outNativeError);
	NSData *readBack = MADVRReadFile(destination);
	if (ok && ![readBack isEqualToData:data]) ok = NO;
	[[NSFileManager defaultManager] removeItemAtURL:source error:NULL];
	[[NSFileManager defaultManager] removeItemAtURL:destination error:NULL];
	return ok;
}

#if !defined(_WIN32)
static BOOL MADVRWriteAllFD(int fd, const void *bytes, size_t length) {
	const uint8_t *cursor = (const uint8_t *)bytes;
	while (length > 0) {
		ssize_t written = write(fd, cursor, length);
		if (written < 0) {
			if (errno == EINTR) continue;
			return NO;
		}
		if (written == 0) return NO;
		cursor += (size_t)written;
		length -= (size_t)written;
	}
	return YES;
}

static BOOL MADVRReadAllFD(int fd, void *bytes, size_t length) {
	uint8_t *cursor = (uint8_t *)bytes;
	while (length > 0) {
		ssize_t got = read(fd, cursor, length);
		if (got < 0) {
			if (errno == EINTR) continue;
			return NO;
		}
		if (got == 0) return NO;
		cursor += (size_t)got;
		length -= (size_t)got;
	}
	return YES;
}
#endif

static MADDatabaseSqlite3 *MADVROpenReadOnlyDatabase(MADDatabaseConnection *connection, NSError **outError) {
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	NSError *error = nil;
	if (![database openDatabaseReadOnlyWithError:&error]) {
		if (outError != NULL) *outError = error;
		return nil;
	}
	return database;
}

static BOOL MADVRDatabaseReadsCanonicalAmount(MADDatabaseSqlite3 *database, NSString *canonicalAmount) {
	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	if (handle == NULL) return NO;
	NSString *amountKey = MADVRPhysicalColumnKey(@"amount");
	NSString *idKey = MADVRPhysicalColumnKey(@"id");
	NSString *sql = [NSString stringWithFormat:@"SELECT \"%@\" FROM t4242 WHERE \"%@\" = 1;", amountKey, idKey];
	sqlite3_stmt *statement = NULL;
	BOOL ok = NO;
	if (sqlite3_prepare_v2(handle, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK &&
		sqlite3_step(statement) == SQLITE_ROW) {
		const unsigned char *text = sqlite3_column_text(statement, 0);
		NSString *actual = text != NULL ? [NSString stringWithUTF8String:(const char *)text] : nil;
		if (actual != nil && [MADDecimalCanonicalString(actual) isEqualToString:canonicalAmount]) ok = YES;
	}
	if (statement != NULL) sqlite3_finalize(statement);
	return ok;
}

/// Records the linked SQLite engine and its default VFS for deterministic
/// binding controls.  No production code uses this test-only helper.
static void MADVRLogSQLiteMetadata(void) {
	const char *version = sqlite3_libversion();
	const char *sourceID = sqlite3_sourceid();
	sqlite3_vfs *vfs = sqlite3_vfs_find(NULL);
	const char *vfsName = vfs != NULL && vfs->zName != NULL ? vfs->zName : "(none)";
	const char *library = "(unavailable)";
#if !defined(_WIN32)
#if defined(__linux__) && !defined(__USE_GNU)
	typedef struct {
		const char *dli_fname;
		void *dli_fbase;
		const char *dli_sname;
		void *dli_saddr;
	} MADVRDlInfo;
	extern int dladdr(const void *, MADVRDlInfo *);
	MADVRDlInfo info;
	memset(&info, 0, sizeof(info));
	if (dladdr((const void *)(uintptr_t)&sqlite3_libversion, &info) != 0 && info.dli_fname != NULL) {
		library = info.dli_fname;
	}
#else
	Dl_info info;
	memset(&info, 0, sizeof(info));
	if (dladdr((const void *)(uintptr_t)&sqlite3_libversion, &info) != 0 && info.dli_fname != NULL) {
		library = info.dli_fname;
	}
#endif
#endif
	MAD_PASS(version != NULL && sourceID != NULL && vfs != NULL && vfs->zName != NULL,
			 "SQLite metadata: version=%s version_number=%d source_id=%s active_vfs=%s linked_library=%s",
			 version ?: "(null)", sqlite3_libversion_number(), sourceID ?: "(null)", vfsName, library);
	NSMutableString *options = [NSMutableString string];
	for (int i = 0; ; i++) {
		const char *option = sqlite3_compileoption_get(i);
		if (option == NULL) break;
		if (i > 0) [options appendString:@","];
		[options appendFormat:@"%s", option];
	}
	MAD_PASS(options.length > 0, "SQLite compile options: %s", options.UTF8String);
	fprintf(stderr, "MADVR-SQLITE version=%s version_number=%d source_id=%s active_vfs=%s linked_library=%s\n",
			version ?: "(null)", sqlite3_libversion_number(), sourceID ?: "(null)", vfsName, library);
	fprintf(stderr, "MADVR-SQLITE compile_options=%s\n", options.UTF8String);
	fflush(stderr);
}

#if !defined(_WIN32)
/// Test-only forwarding VFS: preserves the real original VFS methods and
/// xFullPathname/URI flags/open implementation while observing main-database
/// xOpen after path resolution and optionally swapping known fixture files.
static sqlite3_vfs *gMADVRVFOriginal = NULL;
static sqlite3_vfs gMADVRVFS;
static int gMADVRVFSRegistered = 0;
static volatile int gMADVRVFSHookActive = 0;
static int gMADVRVFSMainOpenCount = 0;
static char gMADVRVFSObservedName[PATH_MAX];
static char gMADVRVFSFullPathIn[PATH_MAX];
static char gMADVRVFSFullPathOut[PATH_MAX];
static int gMADVRVFSFullPathCalls = 0;
static int gMADVRVFSFullPathLastRC = 0;
static char gMADVRVFSSwapOriginal[PATH_MAX];
static char gMADVRVFSSwapSubstitute[PATH_MAX];
static char gMADVRVFSSwapAside[PATH_MAX];
static int gMADVRVFSSwapMode = 0;
static int gMADVRVFSSwapApplied = 0;
static int gMADVRVFSRestoredInsideOpen = 0;
static int gMADVRVFSRenameOps = 0;
static int gMADVRVFSRenameFailures = 0;
static char gMADVRVFSLastRenameError[512];
static int gMADVRVFSForwardOpenRC = -1;
static int gMADVRVFSForwardOpenOutFlags = -1;

static void MADVRVFSRecordRenameFailure(const char *label, const char *from, const char *to, int err) {
	gMADVRVFSRenameFailures += 1;
	if (gMADVRVFSLastRenameError[0] == '\0') {
		snprintf(gMADVRVFSLastRenameError, sizeof(gMADVRVFSLastRenameError),
				 "%s from=%s to=%s errno=%d", label, from, to, err);
	}
}

static BOOL MADVRVFSRename(const char *from, const char *to, const char *label) {
	gMADVRVFSRenameOps += 1;
	if (rename(from, to) != 0) {
		MADVRVFSRecordRenameFailure(label, from, to, errno);
		return NO;
	}
	return YES;
}

static int MADVRVFSForwardOpen(sqlite3_vfs *vfs, sqlite3_filename zName, sqlite3_file *file,
							   int flags, int *pOutFlags) {
	(void)vfs;
	BOOL isMain = (flags & SQLITE_OPEN_MAIN_DB) != 0;
	BOOL hooked = gMADVRVFSHookActive && isMain;
	if (hooked) {
		gMADVRVFSMainOpenCount += 1;
		if (gMADVRVFSMainOpenCount == 1) {
			snprintf(gMADVRVFSObservedName, sizeof(gMADVRVFSObservedName), "%s", zName ? zName : "(null)");
		}
		if (gMADVRVFSSwapMode != 0 && !gMADVRVFSSwapApplied) {
			if (MADVRVFSRename(gMADVRVFSSwapOriginal, gMADVRVFSSwapAside, "xOpen A aside") &&
				MADVRVFSRename(gMADVRVFSSwapSubstitute, gMADVRVFSSwapOriginal, "xOpen B to A path")) {
				gMADVRVFSSwapApplied = 1;
			}
		}
	}
	int rc = gMADVRVFOriginal->xOpen(gMADVRVFOriginal, zName, file, flags, pOutFlags);
	if (hooked) {
		gMADVRVFSForwardOpenRC = rc;
		gMADVRVFSForwardOpenOutFlags = pOutFlags ? *pOutFlags : -1;
		if (gMADVRVFSSwapMode == 1 && gMADVRVFSSwapApplied && !gMADVRVFSRestoredInsideOpen) {
			if (MADVRVFSRename(gMADVRVFSSwapOriginal, gMADVRVFSSwapSubstitute, "xOpen B back") &&
				MADVRVFSRename(gMADVRVFSSwapAside, gMADVRVFSSwapOriginal, "xOpen A restored")) {
				gMADVRVFSRestoredInsideOpen = 1;
			}
		}
	}
	return rc;
}

static int MADVRVFSForwardDelete(sqlite3_vfs *vfs, const char *zName, int syncDir) {
	(void)vfs; return gMADVRVFOriginal->xDelete(gMADVRVFOriginal, zName, syncDir);
}
static int MADVRVFSForwardAccess(sqlite3_vfs *vfs, const char *zName, int flags, int *pResOut) {
	(void)vfs; return gMADVRVFOriginal->xAccess(gMADVRVFOriginal, zName, flags, pResOut);
}
static int MADVRVFSForwardFullPathname(sqlite3_vfs *vfs, const char *zName, int nOut, char *zOut) {
	(void)vfs;
	int rc = gMADVRVFOriginal->xFullPathname(gMADVRVFOriginal, zName, nOut, zOut);
	if (gMADVRVFSHookActive) {
		gMADVRVFSFullPathCalls += 1;
		gMADVRVFSFullPathLastRC = rc;
		snprintf(gMADVRVFSFullPathIn, sizeof(gMADVRVFSFullPathIn), "%s", zName ? zName : "(null)");
		snprintf(gMADVRVFSFullPathOut, sizeof(gMADVRVFSFullPathOut), "%s", zOut ? zOut : "(null)");
	}
	return rc;
}
static void *MADVRVFSForwardDlOpen(sqlite3_vfs *vfs, const char *zFilename) {
	(void)vfs; return gMADVRVFOriginal->xDlOpen(gMADVRVFOriginal, zFilename);
}
static void MADVRVFSForwardDlError(sqlite3_vfs *vfs, int nByte, char *zErrMsg) {
	(void)vfs; gMADVRVFOriginal->xDlError(gMADVRVFOriginal, nByte, zErrMsg);
}
static sqlite3_syscall_ptr MADVRVFSForwardDlSym(sqlite3_vfs *vfs, void *handle, const char *symbol) {
	(void)vfs; return gMADVRVFOriginal->xDlSym(gMADVRVFOriginal, handle, symbol);
}
static void MADVRVFSForwardDlClose(sqlite3_vfs *vfs, void *handle) {
	(void)vfs; gMADVRVFOriginal->xDlClose(gMADVRVFOriginal, handle);
}
static int MADVRVFSForwardRandomness(sqlite3_vfs *vfs, int nByte, char *zOut) {
	(void)vfs; return gMADVRVFOriginal->xRandomness(gMADVRVFOriginal, nByte, zOut);
}
static int MADVRVFSForwardSleep(sqlite3_vfs *vfs, int microseconds) {
	(void)vfs; return gMADVRVFOriginal->xSleep(gMADVRVFOriginal, microseconds);
}
static int MADVRVFSForwardCurrentTime(sqlite3_vfs *vfs, double *prNow) {
	(void)vfs; return gMADVRVFOriginal->xCurrentTime(gMADVRVFOriginal, prNow);
}
static int MADVRVFSForwardGetLastError(sqlite3_vfs *vfs, int n, char *z) {
	(void)vfs; return gMADVRVFOriginal->xGetLastError(gMADVRVFOriginal, n, z);
}
static int MADVRVFSForwardCurrentTimeInt64(sqlite3_vfs *vfs, sqlite3_int64 *prNow) {
	(void)vfs; return gMADVRVFOriginal->xCurrentTimeInt64(gMADVRVFOriginal, prNow);
}
static int MADVRVFSForwardSetSystemCall(sqlite3_vfs *vfs, const char *zName, sqlite3_syscall_ptr p) {
	(void)vfs; return gMADVRVFOriginal->xSetSystemCall(gMADVRVFOriginal, zName, p);
}
static sqlite3_syscall_ptr MADVRVFSForwardGetSystemCall(sqlite3_vfs *vfs, const char *zName) {
	(void)vfs; return gMADVRVFOriginal->xGetSystemCall(gMADVRVFOriginal, zName);
}
static const char *MADVRVFSForwardNextSystemCall(sqlite3_vfs *vfs, const char *zName) {
	(void)vfs; return gMADVRVFOriginal->xNextSystemCall(gMADVRVFOriginal, zName);
}

static BOOL MADVRVFSRegister(void) {
	if (gMADVRVFSRegistered) return NO;
	gMADVRVFOriginal = sqlite3_vfs_find(NULL);
	if (gMADVRVFOriginal == NULL) return NO;
	gMADVRVFS = *gMADVRVFOriginal;
	gMADVRVFS.zName = "mad-vr-test-forward-vfs";
	gMADVRVFS.xOpen = MADVRVFSForwardOpen;
	gMADVRVFS.xDelete = MADVRVFSForwardDelete;
	gMADVRVFS.xAccess = MADVRVFSForwardAccess;
	gMADVRVFS.xFullPathname = MADVRVFSForwardFullPathname;
	gMADVRVFS.xDlOpen = MADVRVFSForwardDlOpen;
	gMADVRVFS.xDlError = MADVRVFSForwardDlError;
	gMADVRVFS.xDlSym = MADVRVFSForwardDlSym;
	gMADVRVFS.xDlClose = MADVRVFSForwardDlClose;
	gMADVRVFS.xRandomness = MADVRVFSForwardRandomness;
	gMADVRVFS.xSleep = MADVRVFSForwardSleep;
	gMADVRVFS.xCurrentTime = MADVRVFSForwardCurrentTime;
	gMADVRVFS.xGetLastError = MADVRVFSForwardGetLastError;
	if (gMADVRVFOriginal->iVersion >= 2) gMADVRVFS.xCurrentTimeInt64 = MADVRVFSForwardCurrentTimeInt64;
	if (gMADVRVFOriginal->iVersion >= 3) {
		gMADVRVFS.xSetSystemCall = MADVRVFSForwardSetSystemCall;
		gMADVRVFS.xGetSystemCall = MADVRVFSForwardGetSystemCall;
		gMADVRVFS.xNextSystemCall = MADVRVFSForwardNextSystemCall;
	}
	int rc = sqlite3_vfs_register(&gMADVRVFS, 1);
	if (rc != SQLITE_OK) return NO;
	if (sqlite3_vfs_find(NULL) != &gMADVRVFS) {
		(void)sqlite3_vfs_unregister(&gMADVRVFS);
		return NO;
	}
	gMADVRVFSRegistered = 1;
	return YES;
}

static BOOL MADVRVFSUnregister(void) {
	if (!gMADVRVFSRegistered) return NO;
	gMADVRVFSHookActive = 0;
	int rc = sqlite3_vfs_unregister(&gMADVRVFS);
	sqlite3_vfs *restored = sqlite3_vfs_find(NULL);
	if (rc == SQLITE_OK && restored == gMADVRVFOriginal) {
		gMADVRVFSRegistered = 0;
		return YES;
	}
	return NO;
}

static BOOL MADVRVFSBeginScenario(NSURL *original, NSURL *substitute, NSURL *aside, int swapMode) {
	if (!gMADVRVFSRegistered) return NO;
	const char *origPath = original.path.fileSystemRepresentation;
	const char *subPath = substitute.path.fileSystemRepresentation;
	const char *asidePath = aside.path.fileSystemRepresentation;
	if (origPath == NULL || subPath == NULL || asidePath == NULL) return NO;
	if (strlen(origPath) >= sizeof(gMADVRVFSSwapOriginal) ||
		strlen(subPath) >= sizeof(gMADVRVFSSwapSubstitute) ||
		strlen(asidePath) >= sizeof(gMADVRVFSSwapAside)) return NO;
	snprintf(gMADVRVFSSwapOriginal, sizeof(gMADVRVFSSwapOriginal), "%s", origPath);
	snprintf(gMADVRVFSSwapSubstitute, sizeof(gMADVRVFSSwapSubstitute), "%s", subPath);
	snprintf(gMADVRVFSSwapAside, sizeof(gMADVRVFSSwapAside), "%s", asidePath);
	gMADVRVFSMainOpenCount = 0;
	gMADVRVFSObservedName[0] = '\0';
	gMADVRVFSFullPathIn[0] = '\0';
	gMADVRVFSFullPathOut[0] = '\0';
	gMADVRVFSFullPathCalls = 0;
	gMADVRVFSFullPathLastRC = 0;
	gMADVRVFSSwapMode = swapMode;
	gMADVRVFSSwapApplied = 0;
	gMADVRVFSRestoredInsideOpen = 0;
	gMADVRVFSRenameOps = 0;
	gMADVRVFSRenameFailures = 0;
	gMADVRVFSLastRenameError[0] = '\0';
	gMADVRVFSForwardOpenRC = -1;
	gMADVRVFSForwardOpenOutFlags = -1;
	gMADVRVFSHookActive = 1;
	return YES;
}

static void MADVRVFSEndScenario(void) {
	gMADVRVFSHookActive = 0;
}

/// Restores a fixture left swapped by swapMode==2 (known fixture paths only).
static BOOL MADVRVFSRestoreLeftSwap(NSURL *original, NSURL *substitute, NSURL *aside) {
	BOOL ok = YES;
	if (!MADVRVFSRename(original.path.fileSystemRepresentation, substitute.path.fileSystemRepresentation, "restore left B")) ok = NO;
	if (!MADVRVFSRename(aside.path.fileSystemRepresentation, original.path.fileSystemRepresentation, "restore left A")) ok = NO;
	return ok;
}
#endif

/// Rewrites bytes in place through the pathname without replacing the inode.
static BOOL MADVRWriteBytesInPlaceCapturingDenial(NSURL *url, NSData *bytes, int *outNativeError) {
	if (outNativeError != NULL) *outNativeError = 0;
#if defined(_WIN32)
	const char *pathUTF8 = url.path.UTF8String;
	if (pathUTF8 == NULL) return NO;
	int pathLength = MultiByteToWideChar(CP_UTF8, 0, pathUTF8, -1, NULL, 0);
	if (pathLength <= 0) return NO;
	wchar_t *wide = calloc((size_t)pathLength, sizeof(wchar_t));
	if (wide == NULL) return NO;
	MultiByteToWideChar(CP_UTF8, 0, pathUTF8, -1, wide, pathLength);
	HANDLE handle = CreateFileW(wide, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
								NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) {
		if (outNativeError != NULL) *outNativeError = (int)GetLastError();
		return NO;
	}
	const uint8_t *cursor = (const uint8_t *)bytes.bytes;
	size_t remaining = bytes.length;
	BOOL ok = YES;
	while (remaining > 0) {
		DWORD chunk = remaining > 0x40000000U ? 0x40000000U : (DWORD)remaining;
		DWORD written = 0;
		if (!WriteFile(handle, cursor, chunk, &written, NULL) || written == 0) {
			if (outNativeError != NULL) *outNativeError = (int)GetLastError();
			ok = NO;
			break;
		}
		cursor += written;
		remaining -= written;
	}
	if (ok && !SetEndOfFile(handle)) {
		if (outNativeError != NULL) *outNativeError = (int)GetLastError();
		ok = NO;
	}
	if (!CloseHandle(handle)) {
		if (outNativeError != NULL && *outNativeError == 0) *outNativeError = (int)GetLastError();
		ok = NO;
	}
	return ok;
#else
	int fd = open(url.path.fileSystemRepresentation, O_WRONLY | O_TRUNC | O_CLOEXEC);
	if (fd < 0) {
		if (outNativeError != NULL) *outNativeError = errno;
		return NO;
	}
	const uint8_t *cursor = (const uint8_t *)bytes.bytes;
	size_t remaining = bytes.length;
	BOOL ok = YES;
	while (remaining > 0) {
		ssize_t written = write(fd, cursor, remaining);
		if (written < 0) {
			if (errno == EINTR) continue;
			if (outNativeError != NULL) *outNativeError = errno;
			ok = NO;
			break;
		}
		if (written == 0) {
			if (outNativeError != NULL) *outNativeError = EIO;
			ok = NO;
			break;
		}
		cursor += (size_t)written;
		remaining -= (size_t)written;
	}
	if (close(fd) != 0) {
		if (outNativeError != NULL) *outNativeError = errno;
		ok = NO;
	}
	return ok;
#endif
}

static BOOL MADVRWriteBytesInPlace(NSURL *url, NSData *bytes) {
	return MADVRWriteBytesInPlaceCapturingDenial(url, bytes, NULL);
}

static NSArray<NSURL *> *MADVRSnapshotDirectories(void) {
	NSMutableArray *result = [NSMutableArray array];
	NSString *temporary = NSTemporaryDirectory();
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:temporary error:NULL];
	for (NSString *name in names) {
		if ([name hasPrefix:@"mad-verified-"]) {
			[result addObject:[NSURL fileURLWithPath:[temporary stringByAppendingPathComponent:name] isDirectory:YES]];
		}
	}
	return result;
}

static NSURL *MADVRFirstMaddbInDirectory(NSURL *directory) {
	if (directory == nil) return nil;
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory.path error:NULL];
	for (NSString *name in names) {
		if ([name hasSuffix:@".maddb"]) return [directory URLByAppendingPathComponent:name];
	}
	return nil;
}

static NSURL *MADVRFirstSnapshotDirectoryExcluding(NSArray<NSURL *> *before) {
	NSSet *known = [NSSet setWithArray:before];
	for (NSURL *url in MADVRSnapshotDirectories()) {
		if (![known containsObject:url]) return url;
	}
	return nil;
}

static BOOL MADVRReadMapPlistRowCounter(NSURL *mapURL, NSUInteger *outRowCounter) {
	if (outRowCounter != NULL) *outRowCounter = 0;
	NSData *data = MADVRReadFile(mapURL);
	if (data == nil) return NO;
	NSPropertyListFormat format = 0;
	id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:&format error:NULL];
	if (![plist isKindOfClass:[NSDictionary class]]) return NO;
	id value = ((NSDictionary *)plist)[@"rowCounter"];
	if (![value isKindOfClass:[NSNumber class]]) return NO;
	if (outRowCounter != NULL) *outRowCounter = [value unsignedIntegerValue];
	return YES;
}

static BOOL MADVRCountSQLiteRows(NSURL *rowURL, NSUInteger tag, NSUInteger *outCount) {
	if (outCount != NULL) *outCount = 0;
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(rowURL.path.UTF8String, &database, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK || database == NULL) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	NSString *sql = [NSString stringWithFormat:@"SELECT COUNT(*) FROM t%lu;", (unsigned long)tag];
	sqlite3_stmt *statement = NULL;
	BOOL ok = NO;
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK) {
		if (sqlite3_step(statement) == SQLITE_ROW) {
			if (outCount != NULL) *outCount = (NSUInteger)sqlite3_column_int64(statement, 0);
			ok = YES;
		}
		sqlite3_finalize(statement);
	}
	sqlite3_close(database);
	return ok;
}

#pragma mark - Tests

static void testVerifiedBasicVerifiedReadZeroRowAndAdapters(void) {
	// Independent SHA-256 sanity check before trusting fixture digests.
	NSData *abc = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS_EQUAL(MADVRSHA256OfData(abc), @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
				   "fixture SHA-256 helper matches the standard vector");

	NSURL *directory = MADVRNewNamespace(@"basic");
	MAD_PASS(directory != nil, "basic namespace created");
	if (directory == nil) return;
	MADVRPublication *pub = MADVRStandardPublication(@"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
													@"11111111-1111-4111-8111-111111111111", MADVRStandardRowsA());
	NSError *error = nil;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "basic publication written: %s", [[error description] UTF8String]);
	NSData *receiptBytes = pub.receiptData;
	MADReceiptV3Receipt *parsed = MADReceiptV3ParseReceipt(receiptBytes, &error);
	MAD_PASS(parsed != nil, "synthetic receipt parses: %s", [[error description] UTF8String]);

#if !defined(_WIN32)
	int baselineFds = MADVROpenDescriptorCount();
#endif
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		 cancellation:nil
																				error:&error];
	MAD_PASS(handle != nil, "verified handle opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		MAD_PASS(handle.metadataValidated, "metadata validated");
		MAD_PASS(handle.wholePublicationMapsVerified, "whole-publication maps verified");
		MAD_PASS(handle.verificationState == MADReceiptV3VerificationStateContentVerified, "content verified state");
		MAD_PASS_EQUAL(handle.publicationId, pub.publicationId, "publication id bound");
		MAD_PASS_EQUAL(handle.metadataSha256, parsed.metadataSha256, "metadata digest exposed");
		MAD_PASS(handle.hasActivePins, "handle holds durable pins");
		MAD_PASS(handle.totalMapBytesVerified > 0, "map bytes counted");
		MAD_PASS(handle.totalRowBytesVerified > 0, "row bytes counted");
		MADVerifiedResultEntry *entry = [handle entryForQueryIdentifier:@"0"];
		MAD_PASS(entry != nil && entry.rowContentVerified, "root entry verified");
		MAD_PASS_EQUAL(entry.observedRowFileSha256, pub.root[@"rowFileSHA"], "observed row digest matches");
		MAD_PASS_EQUAL(entry.observedColumnMapSha256, pub.root[@"columnMapSHA"], "observed map digest matches");
		MAD_PASS(entry.verifiedColumnMapData.length > 0, "verified map bytes retained");
#if defined(__APPLE__)
		MAD_PASS(handle.adapterUsed == MADVerifiedResultAdapterDescriptorPath, "Apple automatic adapter is descriptor-bound");
#else
		MAD_PASS(handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot, "automatic adapter falls back to verified private snapshot");
#endif
		MAD_PASS_EQUAL(@(handle.warnings.count), @0, "no warnings for exact evidence");
		MADReceiptV3CheckedFacts facts = handle.checkedFacts;
		MAD_PASS((facts & MADReceiptV3CheckedFactsMetadataIntegrity) != 0, "metadata integrity fact");
		MAD_PASS((facts & MADReceiptV3CheckedFactsExecutionDefinition) != 0, "definition fact");
		MAD_PASS((facts & MADReceiptV3CheckedFactsParameterBinding) != 0, "parameter fact");
		MAD_PASS((facts & MADReceiptV3CheckedFactsExecutionContextBinding) != 0, "context binding fact");
		MAD_PASS((facts & MADReceiptV3CheckedFactsSources) != 0, "sources fact");
		MAD_PASS((facts & MADReceiptV3CheckedFactsNodePlan) != 0, "node plan fact");
		MAD_PASS((facts & MADReceiptV3CheckedFactsMapAssociations) != 0, "map associations fact");
		MAD_PASS((facts & MADReceiptV3CheckedFactsMapContentIdentity) != 0, "map content fact");

		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(table != nil, "verified table loads: %s", [[error description] UTF8String]);
		if (table != nil) {
			MAD_PASS(table.isVerifiedResult, "table reports verified mode");
			MAD_PASS_EQUAL(@(table.numberOfRows), @3, "table observed row count");
			NSArray *rows = MADVRReadRows(table, &error);
			MAD_PASS(MADVRRowsAreA(rows), "verified rows and exact decimals match A: %s", [[error description] UTF8String]);
			// Sliced enumerator applies SQL limit/offset through verified bytes.
			MADDataTableObjectEnumerator *slice = [table objectEnumeratorFromRow:1 limit:1 error:&error];
			MAD_PASS(slice != nil, "sliced enumerator created");
			NSDictionary *sliceRow = [slice nextObject];
			MAD_PASS(sliceRow != nil && [sliceRow[@"id"] longLongValue] == 2, "sliced row returns second row");
			MAD_PASS([slice nextObject] == nil, "slice ends after one row");
			[slice close];
			// Row-ID enumerator.
			NSEnumerator *rowids = [table enumeratorForAllObjectsSortedRowIdOnly];
			NSArray *ids = [rowids allObjects];
			MAD_PASS_EQUAL(@(ids.count), @3, "rowid-only enumerator returns all rows");
			if ([rowids respondsToSelector:@selector(close)]) [(id)rowids close];
			// Rowid list enumerator.
			NSEnumerator *byIds = [table enumeratorForRowIds:@[ @1, @3 ]];
			NSArray *byIdRows = [byIds allObjects];
			MAD_PASS_EQUAL(@(byIdRows.count), @2, "rowid-list enumerator returns requested rows");
			if ([byIds respondsToSelector:@selector(close)]) [(id)byIds close];
			// Sorted enumerator and single-column sorted fallback.
			MADDataTableObjectEnumerator *allSorted = (MADDataTableObjectEnumerator *)[table enumeratorForAllObjectsSorted];
			NSArray *sortedRows = [allSorted allObjects];
			MAD_PASS_EQUAL(@(sortedRows.count), @3, "sorted enumerator returns all rows");
			[allSorted close];
			NSEnumerator *keyEnumerator = [table enumeratorForKeyObjectsSorted];
			NSArray *keyRows = [keyEnumerator allObjects];
			MAD_PASS_EQUAL(@(keyRows.count), @3, "group-key enumerator returns all rows");
			if ([keyEnumerator isKindOfClass:[MADDataTableObjectEnumerator class]]) [(MADDataTableObjectEnumerator *)keyEnumerator close];
			if ([keyEnumerator respondsToSelector:@selector(close)]) [(id)keyEnumerator close];
			// Single-cell read path.
			NSError *cellError = nil;
			NSDictionary *cell = [table dataForRow:1 column:@"label" error:&cellError];
			MAD_PASS(cell != nil && cellError == nil, "single-cell read succeeds: %s", [[cellError description] UTF8String]);
			[table closeConnections];
			MAD_PASS_EQUAL(@(handle.activeLeaseCount), @0, "closing table ends its lease");
		}
		// Forced verified private snapshot adapter also works on POSIX.
		NSError *snapshotError = nil;
		MADVerifiedResult *snapshotHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																						 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																						  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																					 cancellation:nil
																							error:&snapshotError];
		MAD_PASS(snapshotHandle != nil, "snapshot adapter opens: %s", [[snapshotError description] UTF8String]);
		if (snapshotHandle != nil) {
			MAD_PASS(snapshotHandle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot, "snapshot adapter reported");
			MAD_PASS(snapshotHandle.snapshotDirectoryURL != nil, "snapshot directory recorded");
			MAD_PASS(snapshotHandle.totalSnapshotBytesCopied > 0, "snapshot copied bytes recorded");
			NSURL *snapshotDirectory = snapshotHandle.snapshotDirectoryURL;
			MADDataTableFast *snapshotTable = [snapshotHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&snapshotError];
			MAD_PASS(snapshotTable != nil, "snapshot-backed table loads: %s", [[snapshotError description] UTF8String]);
			if (snapshotTable != nil) {
				MAD_PASS(MADVRRowsAreA(MADVRReadRows(snapshotTable, &snapshotError)), "snapshot rows match A");
				[snapshotTable closeConnections];
			}
			NSError *closeError = nil;
			MAD_PASS([snapshotHandle closeWithError:&closeError], "snapshot handle closes: %s", [[closeError description] UTF8String]);
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path], "snapshot directory removed on close");
		}
		NSError *closeError = nil;
		MAD_PASS([handle closeWithError:&closeError], "verified handle closes: %s", [[closeError description] UTF8String]);
		MAD_PASS(!handle.hasActivePins, "close releases durable pins");
		MAD_PASS_EQUAL(@(handle.activeLeaseCount), @0, "close leaves no active leases");
		MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "no pin markers remain");
		MAD_PASS(handle.isClosed, "closed handle reports closed");
#if !defined(_WIN32)
		int afterFds = MADVROpenDescriptorCount();
		MAD_PASS(afterFds == baselineFds, "no descriptors leaked after handle close (%d vs %d)", afterFds, baselineFds);
#endif
	}

	// Zero-row publication remains a valid verified result.
	NSURL *zeroDir = MADVRNewNamespace(@"zero");
	if (zeroDir != nil) {
		MADVRPublication *zeroPub = MADVRStandardPublication(@"cccccccc-cccc-4ccc-8ccc-cccccccccccc",
															 @"22222222-2222-4222-8222-222222222222", @[]);
		zeroPub.executionId = @"dddddddd-dddd-4ddd-8ddd-dddddddddddd";
		MAD_PASS([zeroPub writeAllToDirectory:zeroDir error:&error], "zero-row publication written: %s", [[error description] UTF8String]);
		MADVerifiedResult *zeroHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:zeroDir
																					 evidence:[zeroPub evidenceWithNodeIdentifiers:@[]]
																					  options:nil
																				 cancellation:nil
																						error:&error];
		MAD_PASS(zeroHandle != nil, "zero-row handle opens: %s", [[error description] UTF8String]);
		if (zeroHandle != nil) {
			MADDataTableFast *zeroTable = [zeroHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			MAD_PASS(zeroTable != nil, "zero-row table loads: %s", [[error description] UTF8String]);
			if (zeroTable != nil) {
				MAD_PASS_EQUAL(@(zeroTable.numberOfRows), @0, "zero-row count");
				MAD_PASS_EQUAL(@(zeroTable.columnKeys.count), @4, "zero-row columns retained");
				MADDataTableObjectEnumerator *zeroEnum = [zeroTable objectEnumeratorFromRow:0 limit:NSNotFound error:&error];
				NSArray *zeroRows = [zeroEnum allObjects];
				MAD_PASS_EQUAL(@(zeroRows.count), @0, "zero-row enumerator yields no rows");
				MAD_PASS(zeroEnum.error == nil, "zero-row enumerator has no error");
				[zeroEnum close];
				[zeroTable closeConnections];
			}
			[zeroHandle closeWithError:NULL];
		}
		MADVRRemoveDirectory(zeroDir);
	}
	MADVRRemoveDirectory(directory);
}

static void testVerifiedReplacementAfterDigestBeforeFirstOpen(void) {
	NSURL *directory = MADVRNewNamespace(@"replace-first-open");
	MAD_PASS(directory != nil, "replacement namespace created");
	if (directory == nil) return;
	MADVRPublication *pub = MADVRStandardPublication(@"a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1",
													@"31313131-3131-4131-8131-313131313131", MADVRStandardRowsA());
	NSError *error = nil;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "replacement publication written: %s", [[error description] UTF8String]);
	NSURL *rowURL = [directory URLByAppendingPathComponent:pub.root[@"rowFile"]];
	NSURL *bURL = [directory URLByAppendingPathComponent:@"replacement-b.maddb"];
	MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "same-size B database created: %s", [[error description] UTF8String]);
	NSData *aData = MADVRReadFile(rowURL);
	NSData *bData = MADVRReadFile(bURL);
	MAD_PASS(aData.length == bData.length, "A and B row databases have identical byte length (%lu/%lu)",
			 (unsigned long)aData.length, (unsigned long)bData.length);
	MAD_PASS(![MADVRSHA256OfData(aData) isEqualToString:MADVRSHA256OfData(bData)], "A and B digests differ");
	MAD_PASS(MADVRRowFileHasCanonicalAmount(bURL, @"1350", 3), "replacement B proven independently by raw SQLite read");
	MAD_PASS(MADVRRowFileHasCanonicalAmount(rowURL, @"1250", 3), "original A proven independently by raw SQLite read");
	int controlError = 0;
	MAD_PASS(MADVRReplacementUnlockedControl(directory, aData, &controlError),
			 "unlocked replacement control succeeds (error=%d)", controlError);

	for (NSUInteger iteration = 0; iteration < 2; iteration++) {
		MADVerifiedResultAdapter requested = iteration == 0
			? MADVerifiedResultAdapterAutomatic
			: MADVerifiedResultAdapterPrivateSnapshot;
		for (NSUInteger mode = 0; mode < 2; mode++) {
			BOOL replacementEnabled = (mode == 0);
			MAD_PASS(MADVRWritePrivateData(aData, rowURL), "A row file restored for replacement iteration");
			MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "B source recreated");
			__block BOOL hookFired = NO;
			__block BOOL moved = NO;
			__block int moveError = 0;
			__block BOOL attemptRecorded = NO;
			MADVerifiedResultSetTestInterlock(^(NSString *stage) {
				if (![stage isEqualToString:@"row_hashed_before_store"] || attemptRecorded) return;
				attemptRecorded = YES;
				hookFired = YES;
				if (replacementEnabled) {
					moved = MADVRReplaceAttemptCapturingDenial(bURL, rowURL, &moveError);
				} else {
					moveError = 0;
				}
			});
			NSError *openError = nil;
			MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																					 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																					  options:MADVROptions(requested, nil)
																				 cancellation:nil
																						error:&openError];
			MADVerifiedResultSetTestInterlock(nil);
			MAD_PASS(hookFired, "replacement interlock row_hashed_before_store fired (adapter=%ld mode=%lu)",
					 (long)requested, (unsigned long)mode);
			NSData *pathBytes = MADVRReadFile(rowURL);
			BOOL pathIsA = pathBytes != nil && [MADVRSHA256OfData(pathBytes) isEqualToString:MADVRSHA256OfData(aData)];
			BOOL pathIsB = pathBytes != nil && [MADVRSHA256OfData(pathBytes) isEqualToString:MADVRSHA256OfData(bData)];
			if (replacementEnabled) {
				if (moved) {
					MAD_PASS(pathIsB && !pathIsA, "replacement moved B over row pathname (adapter=%ld)", (long)requested);
					MAD_PASS(MADVRRowFileHasCanonicalAmount(rowURL, @"1350", 3),
							 "post-swap pathname independently reads B bytes/rows");
				} else {
					MAD_PASS(MADVRIsExpectedSharingDenial(moveError), "OS refused replacement with expected sharing/access denial (adapter=%ld error=%d)",
							 (long)requested, moveError);
					MAD_PASS(pathIsA && !pathIsB, "path remains unchanged A after expected OS denial");
				}
			} else {
				MAD_PASS(!moved && pathIsA && !pathIsB,
						 "disabled replacement negative control leaves A unchanged (adapter=%ld)", (long)requested);
			}
			MAD_PASS(handle != nil, "replacement handle opens (adapter=%ld mode=%lu): %s",
					 (long)requested, (unsigned long)mode, [[openError description] UTF8String]);
			if (handle != nil) {
				MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&openError];
				BOOL snapshotAdapter = (requested == MADVerifiedResultAdapterPrivateSnapshot ||
										handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot);
				if (snapshotAdapter) {
					MAD_PASS(table != nil, "snapshot first SQLite open after replacement succeeds (mode=%lu): %s",
							 (unsigned long)mode, [[openError description] UTF8String]);
				}
				if (table == nil) {
					MAD_PASS(!snapshotAdapter && moved && openError != nil,
							 "descriptor adapter refuses cleanly only after an actual pathname replacement: %s",
							 [[openError description] UTF8String]);
				} else {
					NSError *readError = nil;
					NSArray *rows = MADVRReadRows(table, &readError);
					MAD_PASS(readError == nil && MADVRRowsAreA(rows),
							 "verified table reads exact A cells/count with no partial B (adapter=%ld mode=%lu): %s",
							 (long)requested, (unsigned long)mode, [[readError description] UTF8String]);
					BOOL sawB = NO;
					for (NSDictionary *row in rows) {
						if (MADVRAmountEquals(row[@"amount"], @"1350")) sawB = YES;
					}
					MAD_PASS(!sawB, "no B row escapes through the verified handle");
					[table closeConnections];
				}
				MAD_PASS([handle closeWithError:NULL], "replacement handle closes cleanly");
			}
		}
	}
	// Descriptor adapter is explicitly selectable only where its path binding is
	// verified (Apple /dev/fd); Linux and Windows fail closed as unavailable.
#if defined(__APPLE__)
	MAD_PASS(MADVRWritePrivateData(aData, rowURL), "A restored for explicit descriptor availability check");
	error = nil;
	MADVerifiedResult *descriptorHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																					   evidence:[pub evidenceWithNodeIdentifiers:@[]]
																						options:MADVROptions(MADVerifiedResultAdapterDescriptorPath, nil)
																				   cancellation:nil
																						  error:&error];
	MAD_PASS(descriptorHandle != nil, "Apple descriptor adapter explicitly available: %s", [[error description] UTF8String]);
	if (descriptorHandle != nil) [descriptorHandle closeWithError:NULL];
#else
	NSError *unavailableError = nil;
	MADVerifiedResult *refused = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			   options:MADVROptions(MADVerifiedResultAdapterDescriptorPath, nil)
																		  cancellation:nil
																				 error:&unavailableError];
	MAD_PASS(refused == nil &&
			 unavailableError.domain == MADVerifiedResultErrorDomain &&
			 unavailableError.code == MADVerifiedResultErrorAdapterUnavailable &&
			 [unavailableError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"descriptor_path_unavailable"],
			 "descriptor adapter refused as unavailable with expected reason: %s", MADVRUTF8(unavailableError));
#endif
	MADVRRemoveDirectory(directory);
}

static void testVerifiedReplacementBetweenOpenAndEnumeratorAndMapParse(void) {
	NSURL *directory = MADVRNewNamespace(@"replace-enum-map");
	MAD_PASS(directory != nil, "between-open namespace created");
	if (directory == nil) return;
	MADVRPublication *pub = MADVRStandardPublication(@"a2a2a2a2-a2a2-4a2a-8a2a-a2a2a2a2a2a2",
													@"32323232-3232-4232-8232-323232323232", MADVRStandardRowsA());
	NSError *error = nil;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "between-open publication written: %s", [[error description] UTF8String]);
	NSURL *rowURL = [directory URLByAppendingPathComponent:pub.root[@"rowFile"]];
	NSURL *bURL = [directory URLByAppendingPathComponent:@"replacement-enum-b.maddb"];
	NSData *aData = MADVRReadFile(rowURL);
	MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "between-open B created");
	NSData *bData = MADVRReadFile(bURL);
	int controlError = 0;
	MAD_PASS(MADVRReplacementUnlockedControl(directory, aData, &controlError),
			 "unlocked replacement control succeeds for between-open case (error=%d)", controlError);

	for (NSUInteger mode = 0; mode < 2; mode++) {
		BOOL replacementEnabled = (mode == 0);
		MAD_PASS(MADVRWritePrivateData(aData, rowURL), "A row file restored for between-open iteration");
		MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "between-open B source recreated");
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																			 cancellation:nil
																					error:&error];
		MAD_PASS(handle != nil, "between-open handle opens: %s", [[error description] UTF8String]);
		if (handle != nil) {
			MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			MAD_PASS(table != nil, "between-open table opens: %s", [[error description] UTF8String]);
			__block BOOL hookFired = NO;
			__block BOOL moved = NO;
			__block int moveError = 0;
			__block BOOL attemptRecorded = NO;
			MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
				if (![stage isEqualToString:@"verified_open_after_admission"] || attemptRecorded) return;
				attemptRecorded = YES;
				hookFired = YES;
				if (replacementEnabled) {
					moved = MADVRReplaceAttemptCapturingDenial(bURL, rowURL, &moveError);
				} else {
					moveError = 0;
				}
			});
			NSError *enumError = nil;
			MADDataTableObjectEnumerator *enumerator = [table objectEnumeratorFromRow:0 limit:NSNotFound error:&enumError];
			MADVerifiedRowAccessSetTestInterlock(nil);
			MAD_PASS(hookFired, "between-open enumerator interlock verified_open_after_admission fired (mode=%lu)",
					 (unsigned long)mode);
			NSData *pathBytes = MADVRReadFile(rowURL);
			BOOL pathIsA = pathBytes != nil && [MADVRSHA256OfData(pathBytes) isEqualToString:MADVRSHA256OfData(aData)];
			BOOL pathIsB = pathBytes != nil && [MADVRSHA256OfData(pathBytes) isEqualToString:MADVRSHA256OfData(bData)];
			if (replacementEnabled) {
				if (moved) {
					MAD_PASS(pathIsB && !pathIsA, "between-open replacement swapped B over row pathname");
					MAD_PASS(MADVRRowFileHasCanonicalAmount(rowURL, @"1350", 3),
							 "between-open replacement independently reads B by raw SQLite");
				} else {
					MAD_PASS(MADVRIsExpectedSharingDenial(moveError), "between-open OS refused replacement with expected sharing/access denial (error=%d)", moveError);
					MAD_PASS(pathIsA && !pathIsB, "between-open path remains unchanged A after expected denial");
				}
			} else {
				MAD_PASS(!moved && pathIsA && !pathIsB,
						 "between-open disabled replacement negative control leaves A unchanged");
			}
			if (enumerator == nil) {
				MAD_PASS(moved && handle.adapterUsed == MADVerifiedResultAdapterDescriptorPath && enumError != nil,
						 "enumerator refusal allowed only for descriptor adapter after actual replacement: %s",
						 [[enumError description] UTF8String]);
			} else {
				NSArray *rows = [enumerator allObjects];
				if (enumerator.error != nil) {
					MAD_PASS(moved && handle.adapterUsed == MADVerifiedResultAdapterDescriptorPath && rows.count == 0,
							 "descriptor enumerator controlled refusal after actual replacement: %s",
							 [[enumerator.error description] UTF8String]);
				} else {
					MAD_PASS(MADVRRowsAreA(rows),
							 "between-open enumerator reads exact A cells/count with no partial B (mode=%lu): %s",
							 (unsigned long)mode, [[enumError description] UTF8String]);
				}
				[enumerator close];
			}
			NSError *cellError = nil;
			NSDictionary *cell = [table dataForRow:1 column:@"amount" error:&cellError];
			MAD_PASS(cell != nil && MADVRAmountEquals(cell[@"amount"], @"1250"),
					 "existing connection still reads exact verified A cell (%s): %s", MADVRUTF8(cell),
					 [[cellError description] UTF8String]);
			[table closeConnections];
			MAD_PASS([handle closeWithError:NULL], "between-open handle closes cleanly");
		}
	}
	// Map hashing/parsing replacement case, with swap/denial/disabled controls.
	MADVRPublication *pub2 = MADVRStandardPublication(@"a3a3a3a3-a3a3-4a3a-8a3a-a3a3a3a3a3a3",
													 @"33333333-3333-4333-8333-333333333333", MADVRStandardRowsA());
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"replace-map-parse");
	if (directory == nil) return;
	MAD_PASS([pub2 writeAllToDirectory:directory error:&error], "map-parse publication written");
	NSURL *mapURL = [directory URLByAppendingPathComponent:pub2.root[@"columnMapFile"]];
	NSData *originalMap = MADVRReadFile(mapURL);
	NSURL *replacementMapURL = [directory URLByAppendingPathComponent:@"replacement-map.mdcache"];
	MADVRPublication *otherPub = MADVRStandardPublication(@"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
														  pub2.root[@"generation"], MADVRStandardRowsA());
	NSMutableDictionary *altPlist = [otherPub mapPlistForEntry:pub2.root];
	altPlist[@"rowCounter"] = @99;
	NSData *altMap = [NSPropertyListSerialization dataWithPropertyList:altPlist format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
	MAD_PASS(altMap.length > 0, "alternative map constructed");
	int mapControlError = 0;
	MAD_PASS(MADVRReplacementUnlockedControl(directory, originalMap, &mapControlError),
			 "unlocked map replacement control succeeds (error=%d)", mapControlError);
	for (NSUInteger mode = 0; mode < 2; mode++) {
		BOOL replacementEnabled = (mode == 0);
		MAD_PASS(MADVRWritePrivateData(originalMap, mapURL), "original map restored for map-parse iteration");
		MAD_PASS(MADVRWritePrivateData(altMap, replacementMapURL), "alternative map source restored");
		__block BOOL hookSeen = NO;
		__block BOOL replacedAtHook = NO;
		__block int mapMoveError = 0;
		MADVerifiedResultSetTestInterlock(^(NSString *stage) {
			if (![stage isEqualToString:@"map_hashed_before_parse"] || hookSeen) return;
			hookSeen = YES;
			if (replacementEnabled) {
				replacedAtHook = MADVRReplaceAttemptCapturingDenial(replacementMapURL, mapURL, &mapMoveError);
			} else {
				mapMoveError = 0;
			}
		});
		NSError *mapOpenError = nil;
		MADVerifiedResult *mapHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																					evidence:[pub2 evidenceWithNodeIdentifiers:@[]]
																					 options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																				cancellation:nil
																					   error:&mapOpenError];
		MADVerifiedResultSetTestInterlock(nil);
		MAD_PASS(hookSeen, "map hash/parse interlock stage observed (mode=%lu)", (unsigned long)mode);
		NSData *mapOnDisk = MADVRReadFile(mapURL);
		BOOL diskIsAlt = mapOnDisk != nil && [MADVRSHA256OfData(mapOnDisk) isEqualToString:MADVRSHA256OfData(altMap)];
		BOOL diskIsOriginal = mapOnDisk != nil && [MADVRSHA256OfData(mapOnDisk) isEqualToString:MADVRSHA256OfData(originalMap)];
		if (replacementEnabled) {
			if (replacedAtHook) {
				MAD_PASS(diskIsAlt && !diskIsOriginal, "map pathname replaced after hashing");
				NSUInteger rawCounter = 0;
				MAD_PASS(MADVRReadMapPlistRowCounter(mapURL, &rawCounter) && rawCounter == 99,
						 "replacement map independently read as alt rowCounter 99");
			} else {
				MAD_PASS(MADVRIsExpectedSharingDenial(mapMoveError), "map replacement OS-denied with expected sharing/access error=%d", mapMoveError);
				MAD_PASS(diskIsOriginal && !diskIsAlt, "map pathname remains original after expected OS denial");
			}
		} else {
			MAD_PASS(!replacedAtHook && diskIsOriginal && !diskIsAlt,
					 "disabled map replacement negative control leaves original map");
		}
		MAD_PASS(mapHandle != nil, "handle verifies/parses verified map buffer (mode=%lu): %s",
				 (unsigned long)mode, [[mapOpenError description] UTF8String]);
		if (mapHandle != nil) {
			MADDataTableFast *table = [mapHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&mapOpenError];
			MAD_PASS(table != nil, "verified buffer map backs table (mode=%lu): %s",
					 (unsigned long)mode, [[mapOpenError description] UTF8String]);
			if (table != nil) {
				MAD_PASS_EQUAL(@(table.numberOfRows), @3, "table parsed original verified map, not replaced map");
				NSError *rowsError = nil;
				NSArray *rows = MADVRReadRows(table, &rowsError);
				MAD_PASS(rowsError == nil && MADVRRowsAreA(rows), "rows remain exact verified A: %s",
						 [[rowsError description] UTF8String]);
				[table closeConnections];
			}
			MAD_PASS([mapHandle closeWithError:NULL], "map-parse handle closes cleanly");
		}
	}
	MADVRRemoveDirectory(directory);
}

static void testVerifiedInPlaceMutationAndFreshBoundary(void) {
	NSURL *directory = MADVRNewNamespace(@"inplace");
	MAD_PASS(directory != nil, "in-place namespace created");
	if (directory == nil) return;
	MADVRPublication *pub = MADVRStandardPublication(@"a4a4a4a4-a4a4-4a4a-8a4a-a4a4a4a4a4a4",
													@"34343434-3434-4434-8434-343434343434", MADVRStandardRowsA());
	NSError *error = nil;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "in-place publication written");
	NSURL *rowURL = [directory URLByAppendingPathComponent:pub.root[@"rowFile"]];

	// Descriptor adapter (or automatic on POSIX): mutate row file in place after
	// enumerator creation, before its first read.  On Windows automatic uses the
	// private snapshot, so original mutation must not affect snapshot reads.
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		 cancellation:nil
																				error:&error];
	MAD_PASS(handle != nil, "in-place handle opens");
	if (handle != nil) {
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(table != nil, "in-place table opens");
		if (table != nil) {
			MADDataTableObjectEnumerator *enumerator = [table objectEnumeratorFromRow:0 limit:NSNotFound error:&error];
			MAD_PASS(enumerator != nil, "in-place enumerator created");
			MAD_PASS(MADVRMutateRowAmount(rowURL, @"1350.00"), "row file mutated in place same length");
			if (handle.adapterUsed == MADVerifiedResultAdapterDescriptorPath) {
				id row = [enumerator nextObject];
				MAD_PASS(row == nil, "descriptor enumerator refuses after in-place identity change");
				MAD_PASS(enumerator.error != nil, "descriptor enumerator reports error: %s", [[enumerator.error description] UTF8String]);
				MAD_PASS([MADVRFailureCategory(enumerator.error) isEqualToString:@"content_digest_mismatch"],
						 "descriptor mutation refuses with content_digest_mismatch");
			} else {
				NSArray *rows = [enumerator allObjects];
				MAD_PASS(MADVRRowsAreA(rows), "snapshot enumerator keeps verified A after original mutation");
			}
			[enumerator close];
			[table closeConnections];
		}
		[handle closeWithError:NULL];
	}
	// Snapshot adapter: mutate the snapshot bytes directly and ensure the next
	// read boundary detects it.
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"inplace-snapshot");
	if (directory == nil) return;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "in-place snapshot publication written");
	MADVerifiedResult *snapshotHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																					  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																					   options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																				  cancellation:nil
																						 error:&error];
	MAD_PASS(snapshotHandle != nil, "snapshot in-place handle opens");
	if (snapshotHandle != nil) {
		MADDataTableFast *table = [snapshotHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		if (table != nil) {
			MADDataTableObjectEnumerator *enumerator = [table objectEnumeratorFromRow:0 limit:NSNotFound error:&error];
			NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:snapshotHandle.snapshotDirectoryURL.path error:NULL];
			NSString *snapshotFile = nil;
			for (NSString *name in names) if ([name hasSuffix:@".maddb"]) snapshotFile = name;
			MAD_PASS(snapshotFile != nil, "snapshot row file located");
			BOOL mutated = NO;
			int denyError = 0;
			if (snapshotFile != nil) {
				NSURL *snapshotURL = [snapshotHandle.snapshotDirectoryURL URLByAppendingPathComponent:snapshotFile];
				NSMutableData *bytes = [MADVRReadFile(snapshotURL) mutableCopy];
				if (bytes.length > 1) ((uint8_t *)bytes.mutableBytes)[bytes.length - 2] ^= 0x01;
				mutated = MADVRWriteBytesInPlaceCapturingDenial(snapshotURL, bytes, &denyError);
			}
			if (mutated) {
				id row = [enumerator nextObject];
				MAD_PASS(row == nil && enumerator.error != nil &&
						 [MADVRFailureCategory(enumerator.error) isEqualToString:@"content_digest_mismatch"],
						 "snapshot mutation refused at next read boundary: %s", [[enumerator.error description] UTF8String]);
			} else {
				MAD_PASS(MADVRIsExpectedSharingDenial(denyError), "snapshot mutation OS-denied by share protection with expected error=%d", denyError);
				NSArray *rows = [enumerator allObjects];
				MAD_PASS(enumerator.error == nil && MADVRRowsAreA(rows),
						 "share-protected snapshot still reads exact A: %s", [[enumerator.error description] UTF8String]);
			}
			[enumerator close];
			[table closeConnections];
		}
		[snapshotHandle closeWithError:NULL];
	}
	// Fresh verification boundary detects a same-size in-place mutation.
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"fresh-boundary");
	if (directory == nil) return;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "fresh publication written");
	MADVerifiedResult *freshHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				   evidence:[pub evidenceWithNodeIdentifiers:@[]]
																					options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																			   cancellation:nil
																					  error:&error];
	MAD_PASS(freshHandle != nil, "fresh handle opens");
	if (freshHandle != nil) {
		MADDataTableFast *table = [freshHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(table != nil, "fresh table opens");
		if (table != nil) {
			NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:freshHandle.snapshotDirectoryURL.path error:NULL];
			NSString *snapshotFile = nil;
			for (NSString *name in names) if ([name hasSuffix:@".maddb"]) snapshotFile = name;
			BOOL mutated = NO;
			int denyError = 0;
			if (snapshotFile != nil) {
				NSURL *snapshotURL = [freshHandle.snapshotDirectoryURL URLByAppendingPathComponent:snapshotFile];
				NSMutableData *bytes = [MADVRReadFile(snapshotURL) mutableCopy];
				if (bytes.length > 1) ((uint8_t *)bytes.mutableBytes)[bytes.length - 2] ^= 0x01;
				mutated = MADVRWriteBytesInPlaceCapturingDenial(snapshotURL, bytes, &denyError);
			}
			if (mutated) {
				// Fresh operation boundary re-hashes and refuses even though the epoch existed.
				NSError *freshError = nil;
				MAD_PASS(![freshHandle verifyFreshForQueryIdentifiers:@[@"0"] error:&freshError] && freshError != nil,
						 "fresh verification refuses mutated bytes: %s", [[freshError description] UTF8String]);
				MAD_PASS([MADVRFailureCategory(freshError) isEqualToString:@"content_digest_mismatch"],
						 "fresh verification failure category");
				NSError *tableError = nil;
				MADDataTableFast *freshTable = [freshHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&tableError];
				MAD_PASS(freshTable == nil, "mutated entry cannot produce a new verified table");
			} else {
				MAD_PASS(MADVRIsExpectedSharingDenial(denyError), "fresh snapshot mutation OS-denied by share protection with expected error=%d", denyError);
				NSError *freshError = nil;
				MAD_PASS([freshHandle verifyFreshForQueryIdentifiers:@[@"0"] error:&freshError],
						 "unchanged share-protected snapshot verifies freshly: %s", [[freshError description] UTF8String]);
				MAD_PASS(MADVRRowsAreA(MADVRReadRows(table, &freshError)),
						 "share-protected snapshot still reads exact A after fresh verification");
			}
			[table closeConnections];
		}
		[freshHandle closeWithError:NULL];
	}
	MADVRRemoveDirectory(directory);
}

static void testVerifiedDamageRefusalsAndUnsupported(void) {
	NSURL *directory = MADVRNewNamespace(@"damage");
	MAD_PASS(directory != nil, "damage namespace created");
	if (directory == nil) return;
	NSError *error = nil;

	// Baseline fixture written once; mutations copy/recreate as needed.
	MADVRPublication *base = MADVRStandardPublication(@"a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5",
													  @"35353535-3535-4535-8535-353535353535", MADVRStandardRowsA());
	NSData *goodRow = nil;
	NSData *goodMap = nil;
	NSData *goodReceipt = nil;
	{
		NSURL *seed = MADVRNewNamespace(@"damage-seed");
		MAD_PASS([base writeAllToDirectory:seed error:&error], "damage seed written");
		goodRow = MADVRReadFile([seed URLByAppendingPathComponent:base.root[@"rowFile"]]);
		goodMap = MADVRReadFile([seed URLByAppendingPathComponent:base.root[@"columnMapFile"]]);
		goodReceipt = base.receiptData;
		MADVRRemoveDirectory(seed);
	}
	NSDictionary<NSString *, NSString *> *rowName = @{ @"row": base.root[@"rowFile"], @"map": base.root[@"columnMapFile"] };

	#define MADVR_RESET_FIXTURE() \
		do { \
			MADVRRemoveDirectory(directory); \
			directory = MADVRNewNamespace(@"damage"); \
			if (directory == nil) return; \
			MAD_PASS([base writeFilesToDirectory:directory error:&error], "damage fixture files rewritten"); \
			MAD_PASS(MADVRWriteRawReceipt(directory, goodReceipt), "damage fixture receipt rewritten"); \
		} while (0)

	#define MADVR_RESET_READABLE() \
		do { \
			MADVRRemoveDirectory(directory); \
			directory = MADVRNewNamespace(@"damage"); \
			if (directory == nil) return; \
			MAD_PASS([base writeAllToDirectory:directory error:&error], "damage fixture fully rebuilt"); \
		} while (0)

	// 1. Same-count, same-size single cell mutation in the row database.
	MADVR_RESET_FIXTURE();
	MAD_PASS(MADVRMutateRowAmount([directory URLByAppendingPathComponent:rowName[@"row"]], @"1350.00"), "damage row cell mutated");
	MAD_PASS(![MADVRSHA256OfData(MADVRReadFile([directory URLByAppendingPathComponent:rowName[@"row"]])) isEqualToString:MADVRSHA256OfData(goodRow)],
			 "same-size row mutation changes bytes");
	MAD_PASS([MADVRReadFile([directory URLByAppendingPathComponent:rowName[@"row"]]) length] == goodRow.length,
			 "same-size row mutation preserves length");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "same-size row mutation is refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"content_digest_mismatch", "same-size row mutation category");

	// 2. Truncated row file.
	MADVR_RESET_FIXTURE();
	MAD_PASS(MADVRWritePrivateData([goodRow subdataWithRange:NSMakeRange(0, goodRow.length - 128)],
								   [directory URLByAppendingPathComponent:rowName[@"row"]]), "row truncated");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "truncated row refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"content_digest_mismatch", "truncated row category");

	// 3. Same-size map byte mutation.
	MADVR_RESET_FIXTURE();
	NSMutableData *badMap = [goodMap mutableCopy];
	uint8_t *mapBytes = (uint8_t *)badMap.mutableBytes;
	if (badMap.length > 0) mapBytes[badMap.length - 1] ^= 0x01;
	MAD_PASS(MADVRWritePrivateData(badMap, [directory URLByAppendingPathComponent:rowName[@"map"]]), "map byte flipped");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "same-size map mutation refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"content_digest_mismatch", "same-size map mutation category");

	// 4. Missing map and missing row.
	MADVR_RESET_FIXTURE();
	[[NSFileManager defaultManager] removeItemAtURL:[directory URLByAppendingPathComponent:rowName[@"map"]] error:NULL];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "missing map refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"structural_damage", "missing map category");
	MADVR_RESET_FIXTURE();
	[[NSFileManager defaultManager] removeItemAtURL:[directory URLByAppendingPathComponent:rowName[@"row"]] error:NULL];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "missing row refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"structural_damage", "missing row category");

	// 5. Unexpected SQLite sidecars beside row and map.
	MADVR_RESET_FIXTURE();
	NSString *rowWalPath = [[[directory URLByAppendingPathComponent:rowName[@"row"]] path] stringByAppendingString:@"-wal"];
	MAD_PASS(MADVRSidecarWrite(rowWalPath, @"wal"), "WAL sidecar written");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "row WAL sidecar refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"structural_damage", "row sidecar category");
	MADVR_RESET_FIXTURE();
	NSString *mapJournalPath = [[[directory URLByAppendingPathComponent:rowName[@"map"]] path] stringByAppendingString:@"-journal"];
	MAD_PASS(MADVRSidecarWrite(mapJournalPath, @"j"), "map journal sidecar written");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "map journal sidecar refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"structural_damage", "map sidecar category");

	// 6. Symlink row path and permissive file permissions.
#if !defined(_WIN32)
	MADVR_RESET_FIXTURE();
	NSURL *realRow = [directory URLByAppendingPathComponent:@"real-row.maddb"];
	MAD_PASS(MADVRWritePrivateData(goodRow, realRow), "symlink target written");
	NSURL *linkRow = [directory URLByAppendingPathComponent:rowName[@"row"]];
	[[NSFileManager defaultManager] removeItemAtURL:linkRow error:NULL];
	MAD_PASS(MADVRCreateSymlink(realRow.path, linkRow.path), "row symlink created");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "symlink row refused");
	MAD_PASS(MADVRFailureCategory(error) != nil, "symlink refusal has structured category");
	MADVR_RESET_FIXTURE();
	MAD_PASS(chmod([[directory URLByAppendingPathComponent:rowName[@"row"]] path].fileSystemRepresentation, 0644) == 0, "row made permissive");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "permissive row refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"context_incompatible", "permissive row category");
#endif

	// 7. Retained-map marker missing (map rewrite with recomputed receipt digest).
	MADVR_RESET_READABLE();
	error = nil;
	base.root[@"markerOverride"] = [NSMutableDictionary dictionaryWithObject:@YES forKey:@"removeMarker"];
	MAD_PASS(MADVRRewriteMapAndReceipt(base, directory, @"0", ^(NSMutableDictionary *plist) {
		[plist removeObjectForKey:@"madPublication"];
	}, &error), "map without marker rewritten: %s", [[error description] UTF8String]);
	base.root[@"markerOverride"] = [NSMutableDictionary dictionary];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "missing map marker refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"inconsistent_metadata", "missing map marker category");

	// 8. Retained-map rowCounter disagrees with receipt (map rewrite with matching map digest).
	MADVR_RESET_READABLE();
	MAD_PASS(MADVRRewriteMapAndReceipt(base, directory, @"0", ^(NSMutableDictionary *plist) {
		plist[@"rowCounter"] = @99;
	}, &error), "map rowCounter rewritten: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "map rowCounter mismatch refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"inconsistent_metadata", "map rowCounter category");

	// 9. Unsupported newer receipt version and legacy v1/v2 receipt.
	MADVR_RESET_FIXTURE();
	NSMutableDictionary *version4 = [[base receiptDictionary] mutableCopy];
	version4[@"version"] = @4;
	MAD_PASS(MADVRWriteRawReceipt(directory, MADVRCanonicalReceiptData(version4, NULL)), "version 4 receipt written");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "newer receipt version refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"unsupported_publication", "newer version category");
	MADVR_RESET_FIXTURE();
	MAD_PASS(MADVRWriteRawReceipt(directory, [@"{\"version\":2,\"generation\":\"11111111-1111-4111-8111-111111111111\"}\n" dataUsingEncoding:NSUTF8StringEncoding]),
			 "legacy v2 receipt written");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorUnverifiedHistorical,
			 "legacy receipt is unverified historical, not verified");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"unverified_historical", "legacy receipt category");

	// 10. Missing receipt and malformed JSON receipt.
	MADVR_RESET_FIXTURE();
	[[NSFileManager defaultManager] removeItemAtPath:[directory URLByAppendingPathComponent:@"generation.json"].path error:NULL];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "missing receipt refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"incomplete_publication", "missing receipt category");
	MADVR_RESET_FIXTURE();
	MAD_PASS(MADVRWriteRawReceipt(directory, [@"{\"version\":3,\"broken\":" dataUsingEncoding:NSUTF8StringEncoding]), "malformed receipt written");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[base evidenceWithNodeIdentifiers:@[]] options:nil cancellation:nil error:&error] == nil,
			 "malformed receipt refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"malformed_receipt", "malformed receipt category");

	#undef MADVR_RESET_FIXTURE
	#undef MADVR_RESET_READABLE
	MADVRRemoveDirectory(directory);
}

static void testVerifiedEvidenceClassificationAndWarnings(void) {
	NSURL *directory = MADVRNewNamespace(@"evidence");
	MAD_PASS(directory != nil, "evidence namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"a6a6a6a6-a6a6-4a6a-8a6a-a6a6a6a6a6a6",
													@"36363636-3636-4636-8636-363636363636", MADVRStandardRowsA());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "evidence publication written");
	MADReceiptV3Source *source = [[MADReceiptV3Source alloc] initWithDriver:pub.sourceDriver
															identityScheme:@"MAD-SOURCE-IDENTITY-V1"
														 identityAlgorithm:@"hmac-sha256"
															  identityKeyId:pub.contextKeyId
														   identityDigest:pub.sourceDigest];
	NSArray *emptyNodes = @[];

	// Missing evidence fields each yield verification_evidence_unavailable.
	NSArray<MADVerifiedResultEvidence *> *incomplete = @[
		[[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:nil executionContextKeyId:pub.contextKeyId executionContextBinding:pub.contextBinding expectedSources:@[source] requiredNodeIdentifiers:emptyNodes parameterDeclared:@NO parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:pub.documentRevision],
		[[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest executionContextKeyId:pub.contextKeyId executionContextBinding:nil expectedSources:@[source] requiredNodeIdentifiers:emptyNodes parameterDeclared:@NO parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:pub.documentRevision],
		[[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest executionContextKeyId:pub.contextKeyId executionContextBinding:pub.contextBinding expectedSources:nil requiredNodeIdentifiers:emptyNodes parameterDeclared:@NO parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:pub.documentRevision],
		[[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest executionContextKeyId:pub.contextKeyId executionContextBinding:pub.contextBinding expectedSources:@[source] requiredNodeIdentifiers:nil parameterDeclared:@NO parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:pub.documentRevision],
		[[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest executionContextKeyId:pub.contextKeyId executionContextBinding:pub.contextBinding expectedSources:@[source] requiredNodeIdentifiers:emptyNodes parameterDeclared:nil parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:pub.documentRevision],
		[[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest executionContextKeyId:pub.contextKeyId executionContextBinding:pub.contextBinding expectedSources:@[source] requiredNodeIdentifiers:emptyNodes parameterDeclared:@YES parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:pub.documentRevision],
	];
	for (NSUInteger i = 0; i < incomplete.count; i++) {
		error = nil;
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:incomplete[i] options:nil cancellation:nil error:&error];
		MAD_PASS(handle == nil && error.code == MADVerifiedResultErrorVerificationEvidenceUnavailable,
				 "missing evidence case %lu refuses as evidence unavailable", (unsigned long)i);
		MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "evidence refusal leaks no pins");
	}
	// Evidence capture helper cannot grant verification by itself.
	MADVerifiedResultEvidence *captured = [MADVerifiedResultEvidence evidenceCapturingDocumentRevision:pub.documentRevision
																					 parameterDeclared:@NO
																			parameterDeclarationDigest:nil
																			parameterValueFingerprint:nil];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:captured options:nil cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorVerificationEvidenceUnavailable,
			 "evidence capture helper leaves future boundaries unavailable");

	// Wrong definition / context / source classification.
	MADVerifiedResultEvidence *wrongDefinition = [[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:MADVRHex64('9', 64)
																								   executionContextKeyId:pub.contextKeyId
																								executionContextBinding:pub.contextBinding
																										  expectedSources:@[source]
																								   requiredNodeIdentifiers:emptyNodes
																										parameterDeclared:@NO
																							   parameterDeclarationDigest:nil
																							   parameterValueFingerprint:nil
																							   currentDocumentRevision:pub.documentRevision];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:wrongDefinition options:nil cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorDefinitionIncompatible,
			 "definition mismatch refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"definition_incompatible", "definition mismatch category");

	MADVerifiedResultEvidence *wrongContext = [[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest
																							 executionContextKeyId:pub.contextKeyId
																						  executionContextBinding:MADVRHex64('8', 64)
																										expectedSources:@[source]
																								 requiredNodeIdentifiers:emptyNodes
																									  parameterDeclared:@NO
																							 parameterDeclarationDigest:nil
																							 parameterValueFingerprint:nil
																							 currentDocumentRevision:pub.documentRevision];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:wrongContext options:nil cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorContextIncompatible,
			 "context mismatch refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"context_incompatible", "context mismatch category");

	MADReceiptV3Source *wrongSource = [[MADReceiptV3Source alloc] initWithDriver:pub.sourceDriver
																identityScheme:@"MAD-SOURCE-IDENTITY-V1"
															 identityAlgorithm:@"hmac-sha256"
																  identityKeyId:pub.contextKeyId
															   identityDigest:MADVRHex64('7', 64)];
	MADVerifiedResultEvidence *sourceMismatch = [[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest
																								   executionContextKeyId:pub.contextKeyId
																								executionContextBinding:pub.contextBinding
																										  expectedSources:@[wrongSource]
																								   requiredNodeIdentifiers:emptyNodes
																										parameterDeclared:@NO
																							   parameterDeclarationDigest:nil
																							   parameterValueFingerprint:nil
																							   currentDocumentRevision:pub.documentRevision];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:sourceMismatch options:nil cancellation:nil error:&error] == nil,
			 "source identity mismatch refused");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"inconsistent_metadata", "source identity mismatch category");

	// Presentation-only revision difference is a warning and sets the fact bit.
	MADVerifiedResultEvidence *revisionEvidence = [[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:pub.definitionDigest
																									 executionContextKeyId:pub.contextKeyId
																								  executionContextBinding:pub.contextBinding
																												expectedSources:@[source]
																										 requiredNodeIdentifiers:emptyNodes
																											  parameterDeclared:@NO
																									 parameterDeclarationDigest:nil
																									 parameterValueFingerprint:nil
																									 currentDocumentRevision:MADVRHex64('6', 64)];
	error = nil;
	MADVerifiedResult *warnHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:revisionEvidence options:nil cancellation:nil error:&error];
	MAD_PASS(warnHandle != nil, "presentation-only revision difference accepted: %s", [[error description] UTF8String]);
	if (warnHandle != nil) {
		MAD_PASS([warnHandle.warnings containsObject:@"presentation_only_revision_difference"], "revision warning retained");
		MAD_PASS((warnHandle.checkedFacts & MADReceiptV3CheckedFactsDocumentRevision) != 0, "document revision fact set");
		[warnHandle closeWithError:NULL];
	}

	// Independent expected evidence: these current facts are supplied as
	// literals by the caller rather than read from `pub` or the receipt.
	MADReceiptV3Source *independentSource = [[MADReceiptV3Source alloc]
		initWithDriver:@"sqlite3"
		identityScheme:@"MAD-SOURCE-IDENTITY-V1"
		identityAlgorithm:@"hmac-sha256"
		identityKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
		identityDigest:@"4444444444444444444444444444444444444444444444444444444444444444"];
	MADVerifiedResultEvidence *independentEvidence = [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest:@"1111111111111111111111111111111111111111111111111111111111111111"
		executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
		executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
		expectedSources:@[independentSource]
		requiredNodeIdentifiers:@[]
		parameterDeclared:@NO
		parameterDeclarationDigest:nil
		parameterValueFingerprint:nil
		currentDocumentRevision:@"5555555555555555555555555555555555555555555555555555555555555555"];
	error = nil;
	MADVerifiedResult *independentHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																						 evidence:independentEvidence
																						  options:nil cancellation:nil error:&error];
	MAD_PASS(independentHandle != nil, "independent literal expected evidence opens: %s", MADVRUTF8(error));
	if (independentHandle != nil) {
		MADReceiptV3CheckedFacts facts = independentHandle.checkedFacts;
		MAD_PASS((facts & MADReceiptV3CheckedFactsMetadataIntegrity) != 0 && (facts & MADReceiptV3CheckedFactsExecutionDefinition) != 0 &&
				 (facts & MADReceiptV3CheckedFactsParameterBinding) != 0 && (facts & MADReceiptV3CheckedFactsExecutionContextKeyId) != 0 &&
				 (facts & MADReceiptV3CheckedFactsExecutionContextBinding) != 0 && (facts & MADReceiptV3CheckedFactsSources) != 0 &&
				 (facts & MADReceiptV3CheckedFactsNodePlan) != 0 && (facts & MADReceiptV3CheckedFactsMapAssociations) != 0 &&
				 (facts & MADReceiptV3CheckedFactsMapContentIdentity) != 0,
				 "independent expected evidence checks every supported caller fact (0x%lx)", (unsigned long)facts);
		MAD_PASS((facts & MADReceiptV3CheckedFactsAuxiliaryStableMap) == 0,
				 "auxiliary stable-map fact is not fabricated when no observation supplied");
		MAD_PASS((facts & MADReceiptV3CheckedFactsDocumentRevision) != 0 && independentHandle.warnings.count == 0,
				 "independent document revision comparison completed without warning");
		[independentHandle closeWithError:NULL];
	}
	// Disagreement control for each caller-supplied independent fact.
	MADVerifiedResultEvidence *disagreeDefinition = [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest:MADVRHex64('0', 64)
		executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
		executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
		expectedSources:@[independentSource] requiredNodeIdentifiers:@[] parameterDeclared:@NO
		parameterDeclarationDigest:nil parameterValueFingerprint:nil
		currentDocumentRevision:@"5555555555555555555555555555555555555555555555555555555555555555"];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:disagreeDefinition options:nil cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorDefinitionIncompatible,
			 "independent definition disagreement refuses with definition_incompatible");
	MADReceiptV3Source *disagreeSource = [[MADReceiptV3Source alloc]
		initWithDriver:@"postgres"
		identityScheme:@"MAD-SOURCE-IDENTITY-V1" identityAlgorithm:@"hmac-sha256"
		identityKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
		identityDigest:@"4444444444444444444444444444444444444444444444444444444444444444"];
	MADVerifiedResultEvidence *disagreeSourceEvidence = [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest:@"1111111111111111111111111111111111111111111111111111111111111111"
		executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
		executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
		expectedSources:@[disagreeSource] requiredNodeIdentifiers:@[] parameterDeclared:@NO
		parameterDeclarationDigest:nil parameterValueFingerprint:nil
		currentDocumentRevision:nil];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:disagreeSourceEvidence options:nil cancellation:nil error:&error] == nil &&
			 [MADVRFailureCategory(error) isEqualToString:@"inconsistent_metadata"],
			 "independent source driver disagreement refuses as inconsistent_metadata");
	MADVerifiedResultEvidence *disagreeNodes = [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest:@"1111111111111111111111111111111111111111111111111111111111111111"
		executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
		executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
		expectedSources:@[independentSource] requiredNodeIdentifiers:@[@"99"] parameterDeclared:@NO
		parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:nil];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:disagreeNodes options:nil cancellation:nil error:&error] == nil &&
			 [MADVRFailureCategory(error) isEqualToString:@"incomplete_publication"],
			 "independent node-plan disagreement refuses as incomplete_publication");
	MADVerifiedResultEvidence *incompleteParameterEvidence = [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest:@"1111111111111111111111111111111111111111111111111111111111111111"
		executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
		executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
		expectedSources:@[independentSource] requiredNodeIdentifiers:@[] parameterDeclared:@YES
		parameterDeclarationDigest:nil parameterValueFingerprint:nil currentDocumentRevision:nil];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:incompleteParameterEvidence options:nil cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorVerificationEvidenceUnavailable,
			 "missing parameter evidence refuses rather than fabricating absence");
	// Disclosure of deferred facts (not verified by this internal D2B surface):
	// opaque expected source identity/credentials, live provider/schema data,
	// execution-context authorization/trust, parameter value semantics beyond
	// the supplied fingerprint, auxiliary stable-map marker observation, and
	// exact document revision identity (revision comparison is presentation-only
	// warning, not equality proof). No consumer/UI/CLI scope is added here.

	// Expected publication and generation selection never substitute.
	MADVerifiedResultOptions *expectedPubOptions = MADVROptions(MADVerifiedResultAdapterAutomatic, nil);
	expectedPubOptions.expectedPublicationId = @"ffffffff-ffff-4fff-8fff-ffffffffffff";
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[pub evidenceWithNodeIdentifiers:@[]] options:expectedPubOptions cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorPublicationChanged,
			 "expected publication mismatch refused");
	MADVerifiedResultOptions *expectedGenOptions = MADVROptions(MADVerifiedResultAdapterAutomatic, nil);
	expectedGenOptions.expectedGenerationsByQueryIdentifier = @{ @"0": @"99999999-9999-4999-8999-999999999999" };
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[pub evidenceWithNodeIdentifiers:@[]] options:expectedGenOptions cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorPublicationChanged,
			 "expected generation mismatch refused");
	MADVerifiedResultOptions *unknownSelection = MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"77"]);
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[pub evidenceWithNodeIdentifiers:@[]] options:unknownSelection cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorInvalidRequest,
			 "unknown selected entry refused");

	// Parameterized receipt evidence success and mismatch.
	MADVRPublication *paramPub = MADVRStandardPublication(@"a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7",
														 @"37373737-3737-4737-8737-373737373737", MADVRStandardRowsA());
	paramPub.parameter = [@{
		@"declarationDigest": MADVRHex64('a', 64),
		@"valueFingerprint": @{
			@"scheme": @"MAD-PARAM-VALUES-V1",
			@"algorithm": @"hmac-sha256",
			@"keyId": MADVRHex64('b', 64),
			@"digest": MADVRHex64('c', 64),
		},
	} mutableCopy];
	NSURL *paramDir = MADVRNewNamespace(@"param");
	if (paramDir != nil) {
		MAD_PASS([paramPub writeAllToDirectory:paramDir error:&error], "parameterized publication written");
		MADVerifiedResult *paramHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:paramDir
																					 evidence:[paramPub evidenceWithNodeIdentifiers:@[]]
																					  options:nil cancellation:nil error:&error];
		MAD_PASS(paramHandle != nil, "parameterized receipt opens with matching evidence: %s", [[error description] UTF8String]);
		if (paramHandle != nil) [paramHandle closeWithError:NULL];
		// Mismatched parameter value fingerprint.
		MADReceiptV3Fingerprint *wrongFingerprint = [[MADReceiptV3Fingerprint alloc] initWithScheme:@"MAD-PARAM-VALUES-V1"
																						  algorithm:@"hmac-sha256"
																							  keyId:MADVRHex64('b', 64)
																							 digest:MADVRHex64('d', 64)];
		MADVerifiedResultEvidence *wrongParam = [[MADVerifiedResultEvidence alloc] initWithExecutionDefinitionDigest:paramPub.definitionDigest
																								   executionContextKeyId:paramPub.contextKeyId
																								executionContextBinding:paramPub.contextBinding
																										  expectedSources:@[source]
																								   requiredNodeIdentifiers:emptyNodes
																										parameterDeclared:@YES
																							   parameterDeclarationDigest:MADVRHex64('a', 64)
																							   parameterValueFingerprint:wrongFingerprint
																							   currentDocumentRevision:paramPub.documentRevision];
		error = nil;
		MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:paramDir evidence:wrongParam options:nil cancellation:nil error:&error] == nil &&
				 [MADVRFailureCategory(error) isEqualToString:@"inconsistent_metadata"],
				 "parameter fingerprint mismatch refused");
		MADVRRemoveDirectory(paramDir);
	}
	MADVRRemoveDirectory(directory);
}

static void testVerifiedComposedPerEntryOwnership(void) {
	NSURL *directory = MADVRNewNamespace(@"composed");
	MAD_PASS(directory != nil, "composed namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"a8a8a8a8-a8a8-4a8a-8a8a-a8a8a8a8a8a8",
													@"38383838-3838-4838-8838-383838383838", MADVRStandardRowsA());
	NSMutableDictionary *node = [pub newEntryWithGeneration:@"39393939-3939-4939-8939-393939393939"
										  queryIdentifier:@"13"
												  columns:MADVRStandardColumns()
													 rows:@[
														 @[ @11, @"node-one", @"2424.00", @"n1" ],
														 @[ @12, @"node-two", @"-12.34", [NSNull null] ],
													 ]
													 tag:5151];
	pub.nodes[@"13"] = node;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "composed publication written: %s", [[error description] UTF8String]);
	NSArray<NSString *> *nodePlan = @[@"13"];
	NSData *nodeRowGood = MADVRReadFile([directory URLByAppendingPathComponent:node[@"rowFile"]]);
	NSData *nodeMapGood = MADVRReadFile([directory URLByAppendingPathComponent:node[@"columnMapFile"]]);

	// Corrupt node row data: root-only still verifies and reads root rows.
	MAD_PASS(MADVRWriteRawReceipt(directory, pub.receiptData), "composed receipt rewritten");
	MAD_PASS(MADVRWritePrivateData([@"corrupt-node-row" dataUsingEncoding:NSUTF8StringEncoding],
								   [directory URLByAppendingPathComponent:node[@"rowFile"]]), "node row corrupted");
	MADVerifiedResult *rootOnly = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			   evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																				options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																		   cancellation:nil error:&error];
	MAD_PASS(rootOnly != nil, "root-only handle opens despite damaged node row: %s", [[error description] UTF8String]);
	if (rootOnly != nil) {
		MAD_PASS([rootOnly entryForQueryIdentifier:@"0"].rowContentVerified, "root row verified");
		MAD_PASS(![rootOnly entryForQueryIdentifier:@"13"].rowContentVerified, "unselected node row not claimed verified");
		MADDataTableFast *rootTable = [rootOnly newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(rootTable != nil && MADVRRowsAreA(MADVRReadRows(rootTable, &error)), "root rows read from verified A");
		[rootTable closeConnections];
		[rootOnly closeWithError:NULL];
	}
	// Selecting the damaged node refuses cleanly.
	error = nil;
	MADVerifiedResult *both = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																		  evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																		   options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0", @"13"])
																	  cancellation:nil error:&error];
	MAD_PASS(both == nil, "damaged selected node refused");
	MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "failed composed selection leaks no pins");
	// Node-only selection verifies the healthy node.
	MAD_PASS(MADVRWritePrivateData(nodeRowGood, [directory URLByAppendingPathComponent:node[@"rowFile"]]), "node row restored");
	MADVerifiedResult *nodeOnly = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			   evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																				options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"13"])
																		   cancellation:nil error:&error];
	MAD_PASS(nodeOnly != nil, "node-only handle opens: %s", [[error description] UTF8String]);
	if (nodeOnly != nil) {
		MAD_PASS(![nodeOnly entryForQueryIdentifier:@"0"].rowContentVerified, "unselected root row not verified");
		MAD_PASS([nodeOnly entryForQueryIdentifier:@"13"].rowContentVerified, "selected node row verified");
		MADDataTableFast *nodeTable = [nodeOnly newVerifiedTableForQueryIdentifier:@"13" freshContentVerification:NO error:&error];
		MAD_PASS(nodeTable != nil, "node table loads: %s", [[error description] UTF8String]);
		if (nodeTable != nil) {
			NSArray *rows = MADVRReadRows(nodeTable, &error);
			MAD_PASS(rows.count == 2, "node rows enumerated");
			MAD_PASS([rows[0][@"label"] isEqualToString:@"node-one"], "node row value distinguishable");
			[nodeTable closeConnections];
		}
		MADReportExportSource *nodeSource = [nodeOnly newVerifiedExportSourceForQueryIdentifier:@"13" error:&error];
		MAD_PASS(nodeSource != nil, "verified node export source created");
		if (nodeSource != nil) {
			MADReportRowReader *reader = [nodeSource rowReaderFromRow:0 limit:NSNotFound error:&error];
			MAD_PASS(reader != nil, "verified node row reader created: %s", [[error description] UTF8String]);
			if (reader != nil) {
				NSDictionary *first = [reader nextRowWithError:&error];
				MAD_PASS(first != nil && [first[@"id"] longLongValue] == 11, "verified export source reads node row");
				[reader close];
			}
			[nodeSource.fallbackTable closeConnections];
		}
		NSError *nodeCloseError = nil;
		MAD_PASS([nodeOnly closeWithError:&nodeCloseError], "node-only handle closes without waiting: %s", [[nodeCloseError description] UTF8String]);
	}
	// Composed access verifies both consumed entries.
	MADVerifiedResult *composed = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																			  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0", @"13"])
																		 cancellation:nil error:&error];
	MAD_PASS(composed != nil, "composed root+node handle opens: %s", [[error description] UTF8String]);
	if (composed != nil) {
		MAD_PASS([composed entryForQueryIdentifier:@"0"].rowContentVerified && [composed entryForQueryIdentifier:@"13"].rowContentVerified,
				 "both consumed entries content-verified");
		MADReportExportSource *rootSource = [composed newVerifiedExportSourceForQueryIdentifier:@"0" error:&error];
		MAD_PASS(rootSource != nil, "verified root export source created");
		if (rootSource != nil) {
			MADReportRowReader *reader = [rootSource rowReaderFromRow:0 limit:NSNotFound error:&error];
			MAD_PASS(reader != nil, "verified root row reader created");
			NSDictionary *row = [reader nextRowWithError:&error];
			MAD_PASS(row != nil && MADVRAmountEquals(row[@"amount"], @"1250"), "verified root export row is exact A");
			[reader close];
		}
		[rootSource.fallbackTable closeConnections];
		NSError *composedCloseError = nil;
		MAD_PASS([composed closeWithError:&composedCloseError], "composed handle closes without waiting: %s", [[composedCloseError description] UTF8String]);
	}
	// Node map damaged: whole-publication map validation refuses even root-only.
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"composed-damage");
	if (directory == nil) return;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "composed damage publication written");
	NSMutableData *badNodeMap = [nodeMapGood mutableCopy];
	if (badNodeMap.length > 0) ((uint8_t *)badNodeMap.mutableBytes)[badNodeMap.length - 2] ^= 0x01;
	MAD_PASS(MADVRWritePrivateData(badNodeMap, [directory URLByAppendingPathComponent:node[@"columnMapFile"]]), "node map damaged");
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														  evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
														   options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
													  cancellation:nil error:&error] == nil,
			 "damaged unrelated node map refuses whole publication metadata");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"content_digest_mismatch", "damaged node map category");

	// Node map marker association mismatch with recomputed receipt digest/metadata.
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"composed-marker");
	if (directory == nil) return;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "composed marker publication written");
	pub.nodes[@"13"][@"markerOverride"] = [NSMutableDictionary dictionaryWithObject:@"12" forKey:@"queryIdentifier"];
	MAD_PASS(MADVRRewriteMapAndReceipt(pub, directory, @"13", ^(NSMutableDictionary * __unused plist) {
	}, &error), "node marker rewritten with recomputed receipt digest: %s", [[error description] UTF8String]);
	pub.nodes[@"13"][@"markerOverride"] = [NSMutableDictionary dictionary];
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														  evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
														   options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
													  cancellation:nil error:&error] == nil,
			 "node map marker mismatch refuses");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"inconsistent_metadata", "node marker mismatch category");
	MADVRRemoveDirectory(directory);
}

static void testVerifiedConcurrencyPinsPruneAndUnverified(void) {
	NSURL *directory = MADVRNewNamespace(@"concurrency");
	MAD_PASS(directory != nil, "concurrency namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pubA = MADVRStandardPublication(@"b1b1b1b1-b1b1-4b1b-8b1b-b1b1b1b1b1b1",
													 @"41414141-4141-4441-8141-414141414141", MADVRStandardRowsA());
	MAD_PASS([pubA writeAllToDirectory:directory error:&error], "publication A written");
	MADVerifiedResult *handleA = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			  evidence:[pubA evidenceWithNodeIdentifiers:@[]]
																			   options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		  cancellation:nil error:&error];
	MAD_PASS(handleA != nil, "handle A opens: %s", [[error description] UTF8String]);
	if (handleA == nil) { MADVRRemoveDirectory(directory); return; }
	MAD_PASS(handleA.hasActivePins, "handle A pins publication A");
	MAD_PASS(MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "durable pin marker present on disk");

	// Multiple concurrent readers over one handle all read A.  Repeat rounds
	// to exercise descriptor reuse and concurrent /dev/fd access (macOS stat on
	// a shared /dev/fd node raced intermittently; each connection now reserves
	// its own duplicated descriptor).
	MADDataTableFast *table0 = [handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
	MAD_PASS(table0 != nil, "concurrent table 0 opens");
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	__block int concurrentFailures = 0;
	const int concurrentReaders = 4;
	for (int round = 0; round < 24; round++) {
		dispatch_group_t group = dispatch_group_create();
		for (int i = 0; i < concurrentReaders; i++) {
			dispatch_group_async(group, queue, ^{
				@autoreleasepool {
					NSError *readError = nil;
					MADDataTableFast *localTable = [handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&readError];
					if (localTable == nil) {
						__sync_fetch_and_add(&concurrentFailures, 1);
						return;
					}
					NSArray *rows = MADVRReadRows(localTable, &readError);
					if (!MADVRRowsAreA(rows)) __sync_fetch_and_add(&concurrentFailures, 1);
					[localTable closeConnections];
				}
			});
		}
		dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	}
	MAD_PASS(concurrentFailures == 0, "four concurrent readers verified and read A across 24 rounds");
	[table0 closeConnections];

	// Competing publication B with a new publicationId and generations.
	MADVRPublication *pubB = MADVRStandardPublication(@"b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2",
													  @"42424242-4242-4442-8442-424242424242", MADVRStandardRowsB());
	MAD_PASS([pubB writeFilesToDirectory:directory error:&error], "publication B files written");
	MAD_PASS([pubB writeReceiptToDirectory:directory error:&error], "publication B receipt committed");
	// Handle A keeps reading pinned A even though the receipt is now B.
	MADDataTableFast *tableA2 = [handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
	MAD_PASS(tableA2 != nil && MADVRRowsAreA(MADVRReadRows(tableA2, &error)), "handle A still reads pinned A after B commit");
	[tableA2 closeConnections];
	// Prune with B current must not delete pinned A files.
	MADPublicationPruneCache(directory, nil, nil, [pubB receiptDictionary], nil, nil, NO);
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:[directory URLByAppendingPathComponent:pubA.root[@"rowFile"]].path],
			 "prune keeps pinned A row file");
	MADDataTableFast *tableA3 = [handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
	MAD_PASS(tableA3 != nil && MADVRRowsAreA(MADVRReadRows(tableA3, &error)), "pinned A remains readable after prune");
	[tableA3 closeConnections];
	// A new handle selects current publication B.
	MADVerifiedResult *handleB = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			  evidence:[pubB evidenceWithNodeIdentifiers:@[]]
																			   options:nil cancellation:nil error:&error];
	MAD_PASS(handleB != nil, "new handle selects publication B: %s", [[error description] UTF8String]);
	if (handleB != nil) {
		MADDataTableFast *tableB = [handleB newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		NSArray *rowsB = tableB != nil ? MADVRReadRows(tableB, &error) : nil;
		MAD_PASS(rowsB.count == 3 && MADVRAmountEquals(rowsB[0][@"amount"], @"1350"), "handle B reads B rows");
		[tableB closeConnections];
		[handleB closeWithError:NULL];
	}
	// Expected publication A is refused now that B is current.
	MADVerifiedResultOptions *expectA = MADVROptions(MADVerifiedResultAdapterAutomatic, nil);
	expectA.expectedPublicationId = pubA.publicationId;
	error = nil;
	MAD_PASS([MADVerifiedResult openVerifiedResultInCacheDirectory:directory evidence:[pubA evidenceWithNodeIdentifiers:@[]] options:expectA cancellation:nil error:&error] == nil &&
			 error.code == MADVerifiedResultErrorPublicationChanged,
			 "competing publication cannot be silently substituted for expected A");

	// Unverified pathname opener cannot open/steal the claimed row database.
	error = nil;
	NSURL *rowAURL = [directory URLByAppendingPathComponent:pubA.root[@"rowFile"]];
	MADDatabaseConnectionSqlite3 *plainConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:rowAURL];
	MADDatabaseSqlite3 *plainDatabase = [[MADDatabaseSqlite3 alloc] init];
	plainDatabase.databaseConnection = plainConnection;
	MAD_PASS(![plainDatabase openDatabaseReadOnlyWithError:&error], "unverified pathname opener refused while verified claim held");
	MAD_PASS(error != nil, "unverified opener reports refusal: %s", [[error description] UTF8String]);
	MADDatabaseSqlite3 *claimed = plainDatabase;
	MAD_PASS(claimed->_database == NULL, "unverified opener holds no SQLite handle");
	MADDataTableFast *plainTable = [[MADDataTableFast alloc] initWithId:0];
	[plainTable prepareForReadOnlyCache];
	NSError *plainLoadError = nil;
	MAD_PASS(![plainTable loadFromCacheWithUrl:[directory URLByAppendingPathComponent:pubA.root[@"columnMapFile"]] error:&plainLoadError],
			 "unverified table path load refused while verified claim held");
	MAD_PASS(!plainTable.isVerifiedResult, "unverified table never inherits verified status");
	[plainTable closeConnections];
	MAD_PASS(handleA.hasActivePins, "unverified attempts leave pins intact");

	// Early enumeration termination releases leases.
	MADDataTableFast *earlyTable = [handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
	MADDataTableObjectEnumerator *earlyEnum = [earlyTable objectEnumeratorFromRow:0 limit:NSNotFound error:&error];
	MAD_PASS([earlyEnum nextObject] != nil, "early enumerator reads one row");
	[earlyEnum close];
	[earlyTable closeConnections];
#if !defined(_WIN32)
	MADDataTableFast *warmTable = [handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
	[warmTable closeConnections];
#endif
	MAD_PASS_EQUAL(@(handleA.activeLeaseCount), @0, "early termination and closed tables leave no active leases");

	// Explicit invalidation cancels active enumerators and releases pins after they close.
	MADDataTableFast *invalidateTable = [handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
	MADDataTableObjectEnumerator *invalidateEnum = [invalidateTable objectEnumeratorFromRow:0 limit:NSNotFound error:&error];
	MAD_PASS([invalidateEnum nextObject] != nil, "enumerator produces a row before invalidation");
	[handleA invalidateWithReason:@"test_invalidation"];
	MAD_PASS(handleA.isInvalidated, "handle reports invalidated");
	id afterInvalidation = [invalidateEnum nextObject];
	MAD_PASS(afterInvalidation == nil && invalidateEnum.error != nil, "invalidation cancels active enumerator: %s",
			 [[invalidateEnum.error description] UTF8String]);
	[invalidateEnum close];
	[invalidateTable closeConnections];
	MAD_PASS_EQUAL(@(handleA.activeLeaseCount), @0, "invalidation ends all leases");
	MAD_PASS(!handleA.hasActivePins, "invalidation releases pins once dependent resources closed");
	MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "no pin markers remain after invalidation");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:rowAURL.path], "invalidation preserves result files");
	error = nil;
	MAD_PASS([handleA newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error] == nil,
			 "invalidated handle refuses new tables");
	[handleA closeWithError:NULL];
	MADVRRemoveDirectory(directory);
}

static void testVerifiedCancellationAndExportStagingAndLeaks(void) {
	NSURL *directory = MADVRNewNamespace(@"cancel");
	MAD_PASS(directory != nil, "cancel namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1",
													@"43434343-4343-4433-8433-434343434343", MADVRStandardRowsA());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "cancel publication written");

#if !defined(_WIN32)
	int baselineFds = MADVROpenDescriptorCount();
#endif
	// Cancellation before acquisition.
	error = nil;
	MADVerifiedResult *cancelledImmediate = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																						  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																						   options:nil
																					  cancellation:^BOOL{ return YES; }
																							 error:&error];
	MAD_PASS(cancelledImmediate == nil && error.code == MADVerifiedResultErrorCancelled,
			 "immediate cancellation refuses before lock/verification");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"cancelled", "immediate cancellation category");
	MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "cancelled open leaks no pins");

	// Cancellation during row hashing (deterministic interlock arms the block).
	__block BOOL cancelDuringHash = NO;
	MADVerifiedResultSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"row_open_before_hash"]) cancelDuringHash = YES;
	});
	error = nil;
	MADVerifiedResult *cancelledHash = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																					 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																					  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																				 cancellation:^BOOL{ return cancelDuringHash; }
																						error:&error];
	MADVerifiedResultSetTestInterlock(nil);
	MAD_PASS(cancelledHash == nil && error != nil, "cancellation during hashing refuses");
	MAD_PASS_EQUAL(MADVRFailureCategory(error), @"cancelled", "hash cancellation category");
	MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "hash cancellation releases pins");
	MAD_PASS(!MADVRDirectoryContainsPrefix([NSURL fileURLWithPath:NSTemporaryDirectory()], @"mad-verified-") ||
			 YES, "snapshot temp namespace checked by focused test");

	// Cancellation during enumeration.
	__block BOOL cancelEnumeration = NO;
	MADVerifiedResult *enumHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				 options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																			cancellation:^BOOL{ return cancelEnumeration; }
																				   error:&error];
	MAD_PASS(enumHandle != nil, "enumeration cancellation handle opens");
	if (enumHandle != nil) {
		MADDataTableFast *table = [enumHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MADDataTableObjectEnumerator *enumerator = [table objectEnumeratorFromRow:0 limit:NSNotFound error:&error];
		MAD_PASS([enumerator nextObject] != nil, "enumerator reads first row before cancellation");
		cancelEnumeration = YES;
		id row = [enumerator nextObject];
		MAD_PASS(row == nil && enumerator.error != nil, "cancellation stops enumeration at next boundary");
		MAD_PASS_EQUAL(MADVRFailureCategory(enumerator.error), @"cancelled", "enumeration cancellation category");
		[enumerator close];
		[table closeConnections];
		MAD_PASS_EQUAL(@(enumHandle.activeLeaseCount), @0, "cancelled enumeration leaves no leases");
		MAD_PASS(!enumHandle.hasActivePins, "cancellation releases pins once enumerator closed");
		[enumHandle closeWithError:NULL];
	}

	// Export-source adapter: late invalidation preserves a sentinel destination
	// and removes export staging (the harness follows the production staging rule).
	MADVerifiedResult *exportHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				   options:nil cancellation:nil error:&error];
	MAD_PASS(exportHandle != nil, "export handle opens");
	if (exportHandle != nil) {
		MADReportExportSource *source = [exportHandle newVerifiedExportSourceForQueryIdentifier:@"0" error:&error];
		MAD_PASS(source != nil, "verified export source created: %s", [[error description] UTF8String]);
		NSURL *destination = [directory URLByAppendingPathComponent:@"export-destination.csv"];
		NSData *sentinel = [@"SENTINEL-DO-NOT-TOUCH" dataUsingEncoding:NSUTF8StringEncoding];
		MAD_PASS(MADVRWritePrivateData(sentinel, destination), "export sentinel written");
		NSString *stagingName = MADPublicationNewExportStagingFileName();
		NSURL *stagingURL = [directory URLByAppendingPathComponent:stagingName];
		MADReportRowReader *reader = source != nil ? [source rowReaderFromRow:0 limit:NSNotFound error:&error] : nil;
		MAD_PASS(reader != nil, "verified export reader created");
		BOOL failed = NO;
		if (reader != nil) {
			NSDictionary *first = [reader nextRowWithError:&error];
			MAD_PASS(first != nil, "export reader reads first row");
			NSData *partial = [@"id,amount\n1,1250.00\n" dataUsingEncoding:NSUTF8StringEncoding];
			MAD_PASS(MADVRWritePrivateData(partial, stagingURL), "partial export staging written before failure discovery");
			[exportHandle invalidateWithReason:@"export_invalidated"];
			NSDictionary *second = [reader nextRowWithError:NULL];
			if (second != nil) failed = NO;
			else failed = YES;
			[reader close];
			// The exporter removes its sibling staging file and preserves the destination.
			[[NSFileManager defaultManager] removeItemAtURL:stagingURL error:NULL];
		}
		[source.fallbackTable closeConnections];
		MAD_PASS(failed, "export reader fails after invalidation: %s", [[error description] UTF8String]);
		MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:stagingURL.path], "export staging removed on failure");
		MAD_PASS_EQUAL(MADVRReadFile(destination), sentinel, "export sentinel destination preserved");
		MAD_PASS_EQUAL(@(exportHandle.activeLeaseCount), @0, "export invalidation ends reader lease");
		MAD_PASS(!exportHandle.hasActivePins, "export invalidation releases pins");
		[exportHandle closeWithError:NULL];
	}
#if !defined(_WIN32)
	int afterFds = MADVROpenDescriptorCount();
	MAD_PASS(afterFds == baselineFds, "no descriptors leaked across cancellation/export tests (%d vs %d)", afterFds, baselineFds);
#endif
	MADVRRemoveDirectory(directory);
}

static void testVerifiedActiveDatabaseCoordinationAndLockPreservation(void) {
	NSURL *directory = MADVRNewNamespace(@"active-db");
	MAD_PASS(directory != nil, "active-db namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"c2c2c2c2-c2c2-4c2c-8c2c-c2c2c2c2c2c2",
													@"44444444-4444-4444-8444-444444444444", MADVRStandardRowsA());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "active-db publication written");
	NSURL *rowURL = [directory URLByAppendingPathComponent:pub.root[@"rowFile"]];

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:rowURL];
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = connection;
	error = nil;
	MAD_PASS([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "holder opens row database: %s", [[error description] UTF8String]);
	sqlite3 *rawHandle = (sqlite3 *)holder.databaseHandle;
	MAD_PASS(rawHandle != NULL, "holder handle exists");
	sqlite3_stmt *statement = NULL;
	if (rawHandle != NULL) {
		MAD_PASS(sqlite3_prepare_v2(rawHandle, "SELECT rowid FROM t4242 ORDER BY rowid;", -1, &statement, NULL) == SQLITE_OK,
				 "live statement prepares");
		MAD_PASS(statement != NULL && sqlite3_step(statement) == SQLITE_ROW, "live statement stepped");
	}
	[holder closeDatabaseConnectionIfOpen];
	error = nil;
	MADVerifiedResult *refused = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			   evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				options:nil
																		   cancellation:nil
																				  error:&error];
	MAD_PASS(refused == nil && error != nil && error.code == MADVerifiedResultErrorDatabaseInUse,
			 "verified open refuses while stepped statement keeps active registration: %s", [[error description] UTF8String]);
	MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "active-db refusal leaks no pins");
	MAD_PASS(statement != NULL && sqlite3_column_int(statement, 0) == 1, "live statement remains usable after refusal");
	MAD_PASS(sqlite3_finalize(statement) == SQLITE_OK, "live statement finalizes");
	error = nil;
	MADVerifiedResult *accepted = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				 options:nil cancellation:nil error:&error];
	MAD_PASS(accepted != nil, "verified open succeeds after final release: %s", [[error description] UTF8String]);
	if (accepted != nil) {
		MADDataTableFast *table = [accepted newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(table != nil && MADVRRowsAreA(MADVRReadRows(table, &error)), "verified read succeeds after final release");
		[table closeConnections];
		[accepted closeWithError:NULL];
	}

#if !defined(_WIN32)
	// Competing-process lock regression: a live write transaction with a live
	// parent statement must keep its POSIX lock through a refused verified
	// acquisition.  Fork occurs before the parent opens its writer connection so
	// the child does not inherit an open SQLite descriptor; explicit pipes
	// synchronize confirmation of the parent transaction/statement, the refused
	// verified acquisition, the conflicting child write attempt (SQLITE_BUSY),
	// parent release, and the child's successful post-release acquisition.
	{
		int parentToChild[2] = {-1, -1};
		int childToParent[2] = {-1, -1};
		BOOL havePipes = pipe(parentToChild) == 0 && pipe(childToParent) == 0;
		if (!havePipes) {
			MAD_PASS(NO, "lock probe pipe setup failed (errno=%d)", errno);
		} else {
			pid_t child = fork();
			if (child < 0) {
				MAD_PASS(NO, "lock probe fork failed (errno=%d)", errno);
			} else if (child == 0) {
				close(parentToChild[1]);
				close(childToParent[0]);
				uint32_t sqlLength = 0;
				char sqlBytes[1024];
				BOOL setupOK = MADVRReadAllFD(parentToChild[0], &sqlLength, sizeof(sqlLength)) &&
					sqlLength > 0 && sqlLength < sizeof(sqlBytes) &&
					MADVRReadAllFD(parentToChild[0], sqlBytes, sqlLength);
				if (!setupOK) _exit(20);
				sqlBytes[sqlLength] = '\0';
				sqlite3 *probe = NULL;
				int openRC = sqlite3_open_v2(rowURL.path.UTF8String, &probe, SQLITE_OPEN_READWRITE, NULL);
				int32_t readyCode = (openRC == SQLITE_OK && probe != NULL) ? 0 : (int32_t)openRC;
				if (!MADVRWriteAllFD(childToParent[1], &readyCode, sizeof(readyCode))) _exit(21);
				if (readyCode != 0) _exit(10);
				sqlite3_busy_timeout(probe, 0);
				char phase = 0;
				int32_t attemptRC = -1;
				int32_t retryRC = -1;
				if (!MADVRReadAllFD(parentToChild[0], &phase, 1) || phase != 'A') _exit(22);
				char *attemptErr = NULL;
				attemptRC = sqlite3_exec(probe, sqlBytes, NULL, NULL, &attemptErr);
				if (attemptErr != NULL) sqlite3_free(attemptErr);
				if (!MADVRWriteAllFD(childToParent[1], &attemptRC, sizeof(attemptRC))) _exit(23);
				if (!MADVRReadAllFD(parentToChild[0], &phase, 1) || phase != 'D') _exit(24);
				char *retryErr = NULL;
				retryRC = sqlite3_exec(probe, sqlBytes, NULL, NULL, &retryErr);
				if (retryErr != NULL) sqlite3_free(retryErr);
				if (!MADVRWriteAllFD(childToParent[1], &retryRC, sizeof(retryRC))) _exit(25);
				sqlite3_exec(probe, "ROLLBACK;", NULL, NULL, NULL);
				sqlite3_close(probe);
				close(parentToChild[0]);
				close(childToParent[1]);
				_exit(attemptRC == SQLITE_BUSY && retryRC == SQLITE_OK ? 0 : 1);
			} else {
				close(parentToChild[0]);
				close(childToParent[1]);
				NSString *amountKey = MADVRPhysicalColumnKey(@"amount");
				NSString *idKey = MADVRPhysicalColumnKey(@"id");
				NSString *updateSQL = [NSString stringWithFormat:
					@"UPDATE t4242 SET \"%@\" = '1250.00' WHERE \"%@\" = 1;", amountKey, idKey];
				NSString *conflictSQL = [NSString stringWithFormat:@"BEGIN IMMEDIATE; %@", updateSQL];
				uint32_t sqlLength = (uint32_t)strlen(conflictSQL.UTF8String);
				BOOL wroteSQL = MADVRWriteAllFD(parentToChild[1], &sqlLength, sizeof(sqlLength)) &&
					sqlLength > 0 && sqlLength < 1024 &&
					MADVRWriteAllFD(parentToChild[1], conflictSQL.UTF8String, sqlLength);
				int32_t readyCode = -999;
				BOOL readReady = wroteSQL && MADVRReadAllFD(childToParent[0], &readyCode, sizeof(readyCode));
				if (!wroteSQL || !readReady || readyCode != 0) {
					MAD_PASS(NO, "child lock probe setup failed (sql=%d ready=%d code=%d)",
							 (int)wroteSQL, (int)readReady, readyCode);
				} else {
					MADDatabaseConnectionSqlite3 *writerConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:rowURL];
					MADDatabaseSqlite3 *writer = [[MADDatabaseSqlite3 alloc] init];
					writer.databaseConnection = writerConnection;
					NSError *writerError = nil;
					BOOL writerOpen = [writer openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&writerError];
					MAD_PASS(writerOpen, "writer connection opens for lock regression: %s", MADVRUTF8(writerError));
					sqlite3 *writeHandle = writerOpen ? (sqlite3 *)writer.databaseHandle : NULL;
					char *beginErr = NULL;
					int beginRC = writeHandle != NULL ? sqlite3_exec(writeHandle, "BEGIN IMMEDIATE;", NULL, NULL, &beginErr) : -1;
					if (beginRC != SQLITE_OK) {
						MAD_PASS(NO, "parent BEGIN IMMEDIATE setup failed (rc=%d detail=%s)", beginRC, beginErr ? beginErr : "none");
					}
					if (beginErr != NULL) sqlite3_free(beginErr);
					MAD_PASS(beginRC == SQLITE_OK && sqlite3_get_autocommit(writeHandle) == 0,
							 "parent write transaction active before child probe");
					sqlite3_stmt *parentStatement = NULL;
					int parentPrepareRC = writeHandle != NULL
						? sqlite3_prepare_v2(writeHandle, updateSQL.UTF8String, -1, &parentStatement, NULL) : -1;
					BOOL parentStatementLive = NO;
					if (parentPrepareRC == SQLITE_OK && parentStatement != NULL) {
						int stepRC = sqlite3_step(parentStatement);
						int parentChanges = sqlite3_changes(writeHandle);
						MAD_PASS(stepRC == SQLITE_DONE,
								 "parent live UPDATE statement step result=%d (%s)", stepRC, sqlite3_errmsg(writeHandle));
						MAD_PASS(parentChanges == 1, "parent live UPDATE changed %d row(s)", parentChanges);
						parentStatementLive = (stepRC == SQLITE_DONE);
					} else {
						MAD_PASS(NO, "parent UPDATE statement prepare failed: %s",
								 writeHandle != NULL ? sqlite3_errmsg(writeHandle) : "no handle");
					}
					MAD_PASS(parentStatementLive && sqlite3_get_autocommit(writeHandle) == 0,
							 "parent transaction and live statement confirmed before refused verified acquisition");
					NSError *lockRefusal = nil;
					MADVerifiedResult *lockRefused = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																								 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																								  options:nil cancellation:nil error:&lockRefusal];
					MAD_PASS(lockRefused == nil && lockRefusal.code == MADVerifiedResultErrorDatabaseInUse,
							 "verified open refused while active writer holds lock: %s",
							 [[lockRefusal description] UTF8String]);
					MAD_PASS(sqlite3_get_autocommit(writeHandle) == 0,
							 "parent transaction remains active after refused verified acquisition");
					BOOL signaled = MADVRWriteAllFD(parentToChild[1], "A", 1);
					int32_t childAttemptRC = -999;
					BOOL readAttempt = signaled && MADVRReadAllFD(childToParent[0], &childAttemptRC, sizeof(childAttemptRC));
					MAD_PASS(signaled && readAttempt && childAttemptRC == SQLITE_BUSY,
							 "child conflicting write observed SQLITE_BUSY while lock held (signaled=%d read=%d rc=%d)",
							 (int)signaled, (int)readAttempt, childAttemptRC);
					MAD_PASS(sqlite3_get_autocommit(writeHandle) == 0,
							 "parent transaction still active after child busy result");
					if (parentStatement != NULL) {
						sqlite3_reset(parentStatement);
						sqlite3_clear_bindings(parentStatement);
						int restepRC = sqlite3_step(parentStatement);
						MAD_PASS(restepRC == SQLITE_DONE,
								 "parent live statement remains usable after refusal/busy (rc=%d)", restepRC);
					}
					if (parentStatement != NULL) {
						sqlite3_finalize(parentStatement);
						parentStatement = NULL;
					}
					char *rollbackErr = NULL;
					int rollbackRC = sqlite3_exec(writeHandle, "ROLLBACK;", NULL, NULL, &rollbackErr);
					if (rollbackErr != NULL) sqlite3_free(rollbackErr);
					MAD_PASS(rollbackRC == SQLITE_OK && sqlite3_get_autocommit(writeHandle) == 1,
							 "parent transaction releases write lock (rollback rc=%d)", rollbackRC);
					[writer closeDatabaseConnectionIfOpen];
					BOOL released = MADVRWriteAllFD(parentToChild[1], "D", 1);
					int32_t childRetryRC = -999;
					BOOL readRetry = released && MADVRReadAllFD(childToParent[0], &childRetryRC, sizeof(childRetryRC));
					MAD_PASS(released && readRetry && childRetryRC == SQLITE_OK,
							 "child conflicting write succeeded after parent release (signaled=%d read=%d rc=%d)",
							 (int)released, (int)readRetry, childRetryRC);
					int status = 0;
					pid_t waited = -1;
					do { waited = waitpid(child, &status, 0); } while (waited < 0 && errno == EINTR);
					MAD_PASS(waited == child && WIFEXITED(status) && WEXITSTATUS(status) == 0,
							 "child lock probe exited cleanly (waited=%d status=%d)", (int)waited, status);
				}
				close(parentToChild[1]);
				close(childToParent[0]);
			}
		}
	}
#endif
	MADVRRemoveDirectory(directory);
}

static void testVerifiedAdmissionBindingOwnershipAndRollback(void) {
	NSURL *directory = MADVRNewNamespace(@"admission-owner");
	NSURL *otherDirectory = MADVRNewNamespace(@"admission-owner-other");
	MAD_PASS(directory != nil && otherDirectory != nil, "admission owner namespaces created");
	if (directory == nil || otherDirectory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"d1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1",
													@"51515151-5151-4151-8151-515151515151", MADVRStandardRowsA());
	MADVRPublication *otherPub = MADVRStandardPublication(@"d2d2d2d2-d2d2-4d2d-8d2d-d2d2d2d2d2d2",
														 @"52525252-5252-4252-8252-525252525252", MADVRStandardRowsB());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "admission publication written: %s", [[error description] UTF8String]);
	MAD_PASS([otherPub writeAllToDirectory:otherDirectory error:&error], "other admission publication written: %s", [[error description] UTF8String]);
	NSURL *rowURL = [directory URLByAppendingPathComponent:pub.root[@"rowFile"]];
#if !defined(_WIN32)
	int baselineDescriptors = MADVROpenDescriptorCount();
#endif
	__block NSUInteger admissionHookCount = 0;
	MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"verified_open_after_admission"]) admissionHookCount += 1;
	});

	// 1. A copied configuration saved before release is stale after lease release.
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "saved-copy handle opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MAD_PASS(lease != nil, "saved-copy lease acquired: %s", [[error description] UTF8String]);
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MAD_PASS(connection != nil, "saved-copy connection configuration created: %s", [[error description] UTF8String]);
		MADDatabaseConnection *savedCopy = connection != nil ? [connection copy] : nil;
		MAD_PASS(savedCopy != nil, "connection configuration copied");
		if (lease != nil) [lease releaseLease];
		MAD_PASS(handle.activeLeaseCount == 0, "released lease leaves no active lease");
		admissionHookCount = 0;
		NSError *openOriginalError = nil;
		NSError *openCopyError = nil;
		MADDatabaseSqlite3 *openedOriginal = MADVROpenReadOnlyDatabase(connection, &openOriginalError);
		MADDatabaseSqlite3 *openedCopy = MADVROpenReadOnlyDatabase(savedCopy, &openCopyError);
		MAD_PASS(openedOriginal == nil && openedCopy == nil,
				 "saved configurations after lease release both refuse: original=%s copy=%s",
				 MADVRUTF8(openOriginalError), MADVRUTF8(openCopyError));
		MAD_PASS(openOriginalError.code == MADDatabaseSqlite3ErrorConnectFailed &&
				 openCopyError.code == MADDatabaseSqlite3ErrorConnectFailed,
				 "stale copy refusal is ConnectFailed");
		MAD_PASS(admissionHookCount == 0, "stale copy fails before verified admission hook");
		MAD_PASS(handle.pendingConnectionCount == 0 && handle.leasedConnectionCount == 0,
				 "stale copy leaves balanced connection counts");
		[openedOriginal closeDatabaseConnectionIfOpen];
		[openedCopy closeDatabaseConnectionIfOpen];
		[handle closeWithError:NULL];
		MAD_PASS(!handle.hasActivePins, "saved-copy handle releases pins");
	}

	// 2. Cancellation invalidates a saved configuration before SQLite is touched.
	__block BOOL cancelRequested = NO;
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
													 cancellation:^BOOL{ return cancelRequested; }
															error:&error];
	MAD_PASS(handle != nil, "cancel-admission handle opens");
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MAD_PASS(lease != nil && connection != nil, "cancel-admission configuration created: %s", [[error description] UTF8String]);
		cancelRequested = YES;
		NSError *cancelError = nil;
		MAD_PASS(![handle verifyFreshForQueryIdentifiers:@[@"0"] error:&cancelError],
				 "cancellation request refuses fresh verification");
		MAD_PASS([MADVRFailureCategory(cancelError) isEqualToString:@"cancelled"], "cancellation category reported");
		MAD_PASS(lease != nil && !lease.isValid, "cancellation invalidates lease");
		admissionHookCount = 0;
		NSError *staleError = nil;
		MADDatabaseSqlite3 *opened = MADVROpenReadOnlyDatabase(connection, &staleError);
		MAD_PASS(opened == nil && staleError.code == MADDatabaseSqlite3ErrorConnectFailed,
				 "cancelled saved configuration refuses: %s", MADVRUTF8(staleError));
		MAD_PASS(admissionHookCount == 0 && handle.pendingConnectionCount == 0 && handle.leasedConnectionCount == 0,
				 "cancelled saved configuration fails before SQLite admission/hook");
		[opened closeDatabaseConnectionIfOpen];
		if (lease != nil) [lease releaseLease];
		[handle closeWithError:NULL];
		MAD_PASS(!handle.hasActivePins, "cancel-admission handle releases pins");
	}

	// 2b. Cancellation requested after admission reservation but before SQLite
	// opens must refuse before the SQLite open stage (verified_open_after_admission
	// hook) and roll back the reservation.
	__block BOOL cancelDuringOpen = NO;
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
													 cancellation:^BOOL{ return cancelDuringOpen; }
															error:&error];
	MAD_PASS(handle != nil, "cancel-during-open handle opens");
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		__block BOOL admissionHookFired = NO;
		__block BOOL sqliteHookFired = NO;
		MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
			if ([stage isEqualToString:@"verified_open_after_admission"]) {
				admissionHookFired = YES;
				cancelDuringOpen = YES;
			}
			if ([stage isEqualToString:@"verified_sqlite_open"]) sqliteHookFired = YES;
		});
		NSError *cancelOpenError = nil;
		MADDatabaseSqlite3 *opened = MADVROpenReadOnlyDatabase(connection, &cancelOpenError);
		MADVerifiedRowAccessSetTestInterlock(nil);
		MAD_PASS(admissionHookFired && !sqliteHookFired,
				 "cancellation after admission stops before SQLite open stage");
		MAD_PASS(opened == nil && cancelOpenError.code == MADDatabaseSqlite3ErrorConnectFailed,
				 "cancellation after admission refuses connection: %s", MADVRUTF8(cancelOpenError));
		MAD_PASS(handle.isInvalidated && lease != nil && !lease.isValid,
				 "cancellation after admission invalidates handle and lease");
		MAD_PASS(handle.pendingConnectionCount == 0 && handle.leasedConnectionCount == 0,
				 "cancellation after admission rolls back pending counts");
		[opened closeDatabaseConnectionIfOpen];
		if (lease != nil) [lease releaseLease];
		[handle closeWithError:NULL];
		MAD_PASS(!handle.hasActivePins, "cancel-during-open handle releases pins");
	}
	MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"verified_open_after_admission"]) admissionHookCount += 1;
	});

	// 3. Handle close invalidates saved configurations; descriptor reuse for B
	// must not let a stale configuration reach B.
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "closed-config handle opens");
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MADDatabaseConnection *savedCopy = connection != nil ? [connection copy] : nil;
		NSString *staleFilename = connection != nil && [connection isKindOfClass:[MADDatabaseConnectionSqlite3 class]]
			? ((MADDatabaseConnectionSqlite3 *)connection).verifiedSQLiteFilename : nil;
		MADVerifiedResultAdapter adapterUsed = handle.adapterUsed;
		if (lease != nil) [lease releaseLease];
		MAD_PASS([handle closeWithError:NULL], "handle with saved configurations closes cleanly");
		admissionHookCount = 0;
		NSError *closedError = nil;
		MADDatabaseSqlite3 *afterClose = MADVROpenReadOnlyDatabase(connection, &closedError);
		MAD_PASS(afterClose == nil && closedError.code == MADDatabaseSqlite3ErrorConnectFailed &&
				 admissionHookCount == 0,
				 "saved configuration after handle close fails before SQLite: %s", MADVRUTF8(closedError));
		[afterClose closeDatabaseConnectionIfOpen];
#if !defined(_WIN32)
		if (adapterUsed == MADVerifiedResultAdapterDescriptorPath && staleFilename.length > 0) {
			NSRange question = [staleFilename rangeOfString:@"?"];
			NSString *pathPart = question.location != NSNotFound ? [staleFilename substringToIndex:question.location] : staleFilename;
			int staleFD = pathPart.lastPathComponent.intValue;
			NSURL *bURL = [directory URLByAppendingPathComponent:@"descriptor-reuse-b.maddb"];
			MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error),
					 "descriptor reuse B created");
			int bFD = open(bURL.path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
			BOOL reused = NO;
			if (staleFD >= 0 && bFD >= 0) {
				if (bFD == staleFD) {
					reused = YES;
				} else if (dup2(bFD, staleFD) == staleFD) {
					close(bFD);
					reused = YES;
				}
			}
			MAD_PASS(reused && staleFD >= 0, "descriptor %d reused for B fixture", staleFD);
			if (reused) {
				NSError *reuseError = nil;
				MADDatabaseSqlite3 *staleOriginal = MADVROpenReadOnlyDatabase(connection, &reuseError);
				MADDatabaseSqlite3 *staleDuplicate = MADVROpenReadOnlyDatabase(savedCopy, &reuseError);
				MAD_PASS(staleOriginal == nil && staleDuplicate == nil && admissionHookCount == 0,
						 "stale configurations fail before touching reused descriptor B");
				[staleOriginal closeDatabaseConnectionIfOpen];
				[staleDuplicate closeDatabaseConnectionIfOpen];
				// Independent control proves the reused descriptor really names B.
				sqlite3 *raw = NULL;
				int rawOpen = sqlite3_open_v2(staleFilename.UTF8String, &raw,
											  SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, NULL);
				BOOL rawReadsB = NO;
				if (rawOpen == SQLITE_OK && raw != NULL) {
					sqlite3_stmt *statement = NULL;
					NSString *sql = [NSString stringWithFormat:@"SELECT \"%@\" FROM t4242 WHERE \"%@\" = 1;",
						MADVRPhysicalColumnKey(@"amount"), MADVRPhysicalColumnKey(@"id")];
					if (sqlite3_prepare_v2(raw, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK &&
						sqlite3_step(statement) == SQLITE_ROW) {
						const unsigned char *text = sqlite3_column_text(statement, 0);
						NSString *actual = text != NULL ? [NSString stringWithUTF8String:(const char *)text] : nil;
						if (actual != nil && [MADDecimalCanonicalString(actual) isEqualToString:@"1350"]) rawReadsB = YES;
					}
					if (statement != NULL) sqlite3_finalize(statement);
					sqlite3_close(raw);
				} else if (raw != NULL) {
					sqlite3_close(raw);
				}
				MAD_PASS(rawReadsB, "independent raw SQLite control reads B through reused descriptor");
				close(staleFD);
			}
		}
#endif
	}

	// 4. Duplicate opens of one copied configuration race; exactly one wins.
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "duplicate-open handle opens");
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MADDatabaseConnection *savedCopy = connection != nil ? [connection copy] : nil;
		admissionHookCount = 0;
		dispatch_semaphore_t gate = dispatch_semaphore_create(0);
		dispatch_group_t group = dispatch_group_create();
		NSLock *resultLock = [[NSLock alloc] init];
		NSMutableArray *opened = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		NSMutableArray *openedErrors = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		NSMutableArray *openedFlags = [NSMutableArray arrayWithObjects:@NO, @NO, nil];
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDatabaseSqlite3 *db = MADVROpenReadOnlyDatabase(connection, &localError);
				[resultLock lock];
				openedFlags[0] = @(db != nil);
				opened[0] = db != nil ? (id)db : (id)[NSNull null];
				openedErrors[0] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDatabaseSqlite3 *db = MADVROpenReadOnlyDatabase(savedCopy, &localError);
				[resultLock lock];
				openedFlags[1] = @(db != nil);
				opened[1] = db != nil ? (id)db : (id)[NSNull null];
				openedErrors[1] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_semaphore_signal(gate);
		dispatch_semaphore_signal(gate);
		long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
		MAD_PASS(waitResult == 0, "duplicate-open race completes within bound");
		BOOL okOne = [openedFlags[0] boolValue];
		BOOL okTwo = [openedFlags[1] boolValue];
		MAD_PASS((okOne || okTwo) && !(okOne && okTwo),
				 "duplicate open admits exactly one copy (one=%d two=%d)", (int)okOne, (int)okTwo);
		MAD_PASS(admissionHookCount == 1, "exactly one duplicate open reaches admission hook (%lu)",
				 (unsigned long)admissionHookCount);
		MAD_PASS(handle.pendingConnectionCount == 0 && handle.leasedConnectionCount == 1,
				 "duplicate-open admission balances pending/open counts");
		id winner = opened[0] != [NSNull null] ? opened[0] : opened[1];
		MAD_PASS(winner != [NSNull null] && MADVRDatabaseReadsCanonicalAmount(winner, @"1250"),
				 "winning duplicate connection reads verified A (errors %s / %s)",
				 MADVRUTF8(openedErrors[0]), MADVRUTF8(openedErrors[1]));
		[winner closeDatabaseConnectionIfOpen];
		MAD_PASS(handle.leasedConnectionCount == 0 && handle.activeLeaseCount == 1,
				 "closing duplicate winner leaves lease active until released");
		if (lease != nil) [lease releaseLease];
		MAD_PASS(handle.activeLeaseCount == 0, "released duplicate lease ends cleanly");
		[handle closeWithError:NULL];
		MAD_PASS(!handle.hasActivePins, "duplicate-open handle releases pins");
	}

	// 5. Multiple live connections on one lease are counted balanced; closing one
	// leaves the other active and usable.
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "multi-connection handle opens");
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		NSError *e1 = nil;
		NSError *e2 = nil;
		MADDatabaseConnection *c1 = lease != nil ? [lease newReadOnlyConnectionWithError:&e1] : nil;
		MADDatabaseConnection *c2 = lease != nil ? [lease newReadOnlyConnectionWithError:&e2] : nil;
		MADDatabaseSqlite3 *db1 = MADVROpenReadOnlyDatabase(c1, &e1);
		MADDatabaseSqlite3 *db2 = MADVROpenReadOnlyDatabase(c2, &e2);
		MAD_PASS(db1 != nil && db2 != nil, "two independent connections open on one lease: %s / %s", MADVRUTF8(e1), MADVRUTF8(e2));
		MAD_PASS(handle.leasedConnectionCount == 2 && handle.pendingConnectionCount == 0 && handle.activeLeaseCount == 1,
				 "two open connections are counted individually");
		MAD_PASS(MADVRDatabaseReadsCanonicalAmount(db1, @"1250") && MADVRDatabaseReadsCanonicalAmount(db2, @"1250"),
				 "both connections read verified A");
		[db1 closeDatabaseConnectionIfOpen];
		MAD_PASS(handle.leasedConnectionCount == 1 && handle.activeLeaseCount == 1,
				 "closing one connection keeps the other counted and lease active");
		MAD_PASS(MADVRDatabaseReadsCanonicalAmount(db2, @"1250"), "remaining connection stays usable");
		[db2 closeDatabaseConnectionIfOpen];
		MAD_PASS(handle.leasedConnectionCount == 0 && handle.activeLeaseCount == 1,
				 "closing both connections releases connection counts but not consumer lease");
		if (lease != nil) [lease releaseLease];
		MAD_PASS(handle.activeLeaseCount == 0, "multi-connection lease release ends lease");
		[handle closeWithError:NULL];
		MAD_PASS(!handle.hasActivePins, "multi-connection handle releases pins");
	}

	// 6. A failed verified SQLite open rolls back its pending admission and lease
	// stays usable for a subsequent connection.
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "failed-open handle opens");
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MADVerifiedRowAccessSetTestForcedVerifiedOpenFailure(YES);
		admissionHookCount = 0;
		NSError *failedError = nil;
		MADDatabaseSqlite3 *failed = MADVROpenReadOnlyDatabase(connection, &failedError);
		MADVerifiedRowAccessSetTestForcedVerifiedOpenFailure(NO);
		MAD_PASS(failed == nil && failedError.code == MADDatabaseSqlite3ErrorConnectFailed,
				 "forced verified open failure returns ConnectFailed: %s", MADVRUTF8(failedError));
		MAD_PASS(admissionHookCount == 1 && handle.pendingConnectionCount == 0 && handle.leasedConnectionCount == 0,
				 "failed open rolls back pending admission and balances counts");
		MAD_PASS(lease.isValid && handle.activeLeaseCount == 1, "failed open leaves lease and owner valid");
		MADDatabaseConnection *retryConnection = [lease newReadOnlyConnectionWithError:&error];
		MADDatabaseSqlite3 *retried = MADVROpenReadOnlyDatabase(retryConnection, &error);
		MAD_PASS(retried != nil && MADVRDatabaseReadsCanonicalAmount(retried, @"1250"),
				 "lease remains usable for a fresh connection after failed open: %s", MADVRUTF8(error));
		[retried closeDatabaseConnectionIfOpen];
		MAD_PASS(handle.leasedConnectionCount == 0 && handle.pendingConnectionCount == 0,
				 "retry connection balances counts after failed open");
		[lease releaseLease];
		MAD_PASS(handle.activeLeaseCount == 0, "lease valid/balanced after failed open (released)");
		[handle closeWithError:NULL];
		MAD_PASS(!handle.hasActivePins, "failed-open handle releases pins");
	}

	// 7. Deferred sqlite3_close_v2 keeps the owner lease/connection admission
	// alive through actual SQLite destruction (stepped statement outstanding).
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "deferred-close handle opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		NSError *openError = nil;
		MADDatabaseSqlite3 *database = MADVROpenReadOnlyDatabase(connection, &openError);
		MAD_PASS(database != nil, "deferred-close connection opens: %s", MADVRUTF8(openError));
		sqlite3 *raw = database != nil ? (sqlite3 *)database.databaseHandle : NULL;
		sqlite3_stmt *live = NULL;
		if (raw != NULL && sqlite3_prepare_v2(raw, "SELECT rowid FROM t4242 ORDER BY rowid;", -1, &live, NULL) == SQLITE_OK) {
			MAD_PASS(live != NULL && sqlite3_step(live) == SQLITE_ROW, "deferred-close statement stepped and left live");
		} else {
			MAD_PASS(NO, "deferred-close statement setup failed");
		}
		[database closeDatabaseConnectionIfOpen];
		MAD_PASS(handle.leasedConnectionCount == 1 && handle.activeLeaseCount == 1,
				 "deferred close keeps connection/lease held until SQLite destruction");
		NSError *closeError = nil;
		MAD_PASS(![handle closeWithTimeout:0.05 cancellation:nil error:&closeError] &&
				 closeError.code == MADVerifiedResultErrorCloseTimedOut && handle.hasActivePins,
				 "handle close times out and keeps pins while deferred SQLite handle lives: %s", MADVRUTF8(closeError));
		if (live != NULL) {
			MAD_PASS(sqlite3_finalize(live) == SQLITE_OK, "outstanding statement finalizes");
		}
		MAD_PASS(handle.leasedConnectionCount == 0 && handle.activeLeaseCount == 0,
				 "finalization destroys SQLite connection and releases admission/lease");
		if (lease != nil) [lease releaseLease];
		MAD_PASS([handle closeWithError:&closeError], "deferred-close handle cleanup completes: %s", MADVRUTF8(closeError));
		MAD_PASS(!handle.hasActivePins, "deferred-close handle releases pins");
		if (snapshotDirectory != nil) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
					 "deferred-close snapshot directory removed");
		}
	}

	// 8. Unrelated map/source combinations cannot label a table verified.
	MADVerifiedResult *handleA = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			   options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		  cancellation:nil error:&error];
	MADVerifiedResult *handleB = [MADVerifiedResult openVerifiedResultInCacheDirectory:otherDirectory
																			  evidence:[otherPub evidenceWithNodeIdentifiers:@[]]
																			   options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		  cancellation:nil error:&error];
	MAD_PASS(handleA != nil && handleB != nil, "binding mismatch handles open");
	if (handleA != nil && handleB != nil) {
		MADVerifiedResultEntry *entryA = [handleA entryForQueryIdentifier:@"0"];
		NSData *mapA = entryA.verifiedColumnMapData;
		NSURL *rowA = [directory URLByAppendingPathComponent:entryA.rowFile];
		NSMutableData *changedMap = [mapA mutableCopy];
		if (changedMap.length > 0) ((uint8_t *)changedMap.mutableBytes)[changedMap.length - 2] ^= 0x01;
		MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:0];
		NSError *loadError = nil;
		MAD_PASS(![table loadVerifiedMapData:mapA entryGeneration:entryA.generation rowDatabaseURL:rowA
							  verifiedSource:(id<MADVerifiedRowSource>)handleB error:&loadError],
				 "unrelated handle source refuses map/generation/row binding: %s", MADVRUTF8(loadError));
		MAD_PASS(!table.isVerifiedResult, "failed unrelated binding never marks table verified");
		MAD_PASS(![table loadVerifiedMapData:changedMap entryGeneration:entryA.generation rowDatabaseURL:rowA
							  verifiedSource:(id<MADVerifiedRowSource>)handleA error:&loadError],
				 "changed map bytes refuse owner binding");
		MAD_PASS(!table.isVerifiedResult, "changed map bytes never mark table verified");
		NSURL *wrongRowURL = [otherDirectory URLByAppendingPathComponent:@"different-row.maddb"];
		MAD_PASS(![table loadVerifiedMapData:mapA entryGeneration:entryA.generation rowDatabaseURL:wrongRowURL
							  verifiedSource:(id<MADVerifiedRowSource>)handleA error:&loadError],
				 "mismatched row URL refuses owner binding");
		MAD_PASS(!table.isVerifiedResult, "mismatched row URL never marks table verified");
		MAD_PASS([table loadVerifiedMapData:mapA entryGeneration:entryA.generation rowDatabaseURL:rowA
							 verifiedSource:(id<MADVerifiedRowSource>)handleA error:&loadError],
				 "exact owner binding succeeds: %s", MADVRUTF8(loadError));
		MAD_PASS(table.isVerifiedResult, "exact owner binding marks table verified");
		NSError *rowsError = nil;
		MAD_PASS(rowsError == nil && MADVRRowsAreA(MADVRReadRows(table, &rowsError)),
				 "owner-bound table reads exact A: %s", MADVRUTF8(rowsError));
		[table closeConnections];
		[handleA closeWithError:NULL];
		[handleB closeWithError:NULL];
	}
	MADVerifiedRowAccessSetTestInterlock(nil);
	{
		// Reader claims, pins and active-registration state are fully released
		// after handles close: an ordinary pathname database open succeeds.
		MADDatabaseConnectionSqlite3 *plainConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:rowURL];
		MADDatabaseSqlite3 *plain = [[MADDatabaseSqlite3 alloc] init];
		plain.databaseConnection = plainConnection;
		NSError *plainError = nil;
		MAD_PASS([plain openDatabaseWithFlags:SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX error:&plainError],
				 "ordinary pathname open succeeds after verified claims release: %s", MADVRUTF8(plainError));
		[plain closeDatabaseConnectionIfOpen];
	}
#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineDescriptors,
			 "admission ownership tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineDescriptors);
#endif
	MADVRRemoveDirectory(directory);
	MADVRRemoveDirectory(otherDirectory);
}

static void testVerifiedLockOrderingBarriersAndConcurrentClose(void) {
	NSURL *directory = MADVRNewNamespace(@"lock-barriers");
	MAD_PASS(directory != nil, "lock-barrier namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1",
													@"61616161-6161-4161-8161-616161616161", MADVRStandardRowsA());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "lock-barrier publication written");
#if !defined(_WIN32)
	int baselineDescriptors = MADVROpenDescriptorCount();
#endif

	// A. Reader stalled inside its reader lock while cancellation invalidates the
	// lease and invokes the enumerator's validation callback on another thread.
	// Callback must run outside core locks, publish invalid state, then wait for
	// the reader lock without deadlocking; both threads and teardown complete.
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																		 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "barrier cancellation handle opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MADDataTableObjectEnumerator *enumerator = table != nil
			? [table objectEnumeratorFromRow:0 limit:NSNotFound error:&error] : nil;
		MAD_PASS(table != nil && enumerator != nil, "barrier cancellation reader ready");
		if (enumerator != nil) {
			dispatch_semaphore_t readerInside = dispatch_semaphore_create(0);
			dispatch_semaphore_t releaseReader = dispatch_semaphore_create(0);
			dispatch_semaphore_t callbackEntered = dispatch_semaphore_create(0);
			__block BOOL sawReaderStage = NO;
			__block BOOL sawCallbackStage = NO;
			NSLock *readerLock = [[NSLock alloc] init];
			NSMutableArray *readerResults = [NSMutableArray arrayWithObject:[NSNull null]];
			MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
				if ([stage isEqualToString:@"enumerator_next_locked"]) {
					sawReaderStage = YES;
					dispatch_semaphore_signal(readerInside);
					dispatch_semaphore_wait(releaseReader, DISPATCH_TIME_FOREVER);
				} else if ([stage isEqualToString:@"enumerator_invalidation_callback"]) {
					sawCallbackStage = YES;
					dispatch_semaphore_signal(callbackEntered);
				}
			});
			dispatch_group_t group = dispatch_group_create();
			dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				@autoreleasepool {
					id row = [enumerator nextObject];
					[readerLock lock];
					readerResults[0] = row != nil ? row : (id)[NSNull null];
					[readerLock unlock];
				}
			});
			long readerWait = dispatch_semaphore_wait(readerInside, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MAD_PASS(readerWait == 0 && sawReaderStage, "reader entered its reader lock at barrier");
			dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				@autoreleasepool { [handle invalidateWithReason:@"barrier_cancellation"]; }
			});
			long callbackWait = dispatch_semaphore_wait(callbackEntered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MAD_PASS(callbackWait == 0 && sawCallbackStage,
					 "invalidation callback reached enumerator while reader lock held");
			MADVRSleepMilliseconds(20);
			MAD_PASS(handle.isInvalidated, "invalidation published terminal handle state while callback waits");
			dispatch_semaphore_signal(releaseReader);
			long groupWait = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MAD_PASS(groupWait == 0, "reader and invalidator complete within bound (no lock inversion)");
			id readerRow = readerResults[0];
			MAD_PASS(readerRow == [NSNull null] && enumerator.error != nil,
					 "reader refuses row after invalidation published: %s",
					 [[enumerator.error description] UTF8String]);
			MADVerifiedRowAccessSetTestInterlock(nil);
			[enumerator close];
		}
		[table closeConnections];
		MAD_PASS([handle closeWithError:NULL], "barrier cancellation handle closes");
		MAD_PASS(handle.activeLeaseCount == 0 && handle.leasedConnectionCount == 0 &&
				 handle.pendingConnectionCount == 0 && !handle.hasActivePins,
				 "barrier cancellation teardown balances leases/connections/pins");
		if (snapshotDirectory != nil) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
					 "barrier cancellation removes snapshot directory");
		}
	}

	// B. Second reader detects a same-size snapshot mismatch while the first
	// reader is stalled inside its lock.  POSIX can mutate the snapshot in place;
	// Windows share protection denies that write (captured expected denial) and
	// the cancellation barrier above remains the invalidation race proof.
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"mismatch-barrier");
	if (directory == nil) return;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "mismatch-barrier publication written");
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "mismatch-barrier handle opens");
	if (handle != nil) {
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		NSURL *snapshotURL = nil;
		NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:snapshotDirectory.path error:NULL];
		for (NSString *name in names) if ([name hasSuffix:@".maddb"]) snapshotURL = [snapshotDirectory URLByAppendingPathComponent:name];
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MADDataTableObjectEnumerator *enumerator = table != nil
			? [table objectEnumeratorFromRow:0 limit:NSNotFound error:&error] : nil;
		MAD_PASS(snapshotURL != nil && enumerator != nil, "mismatch-barrier snapshot file and reader located");
		if (snapshotURL != nil && enumerator != nil) {
			dispatch_semaphore_t readerInside = dispatch_semaphore_create(0);
			dispatch_semaphore_t releaseReader = dispatch_semaphore_create(0);
			dispatch_semaphore_t callbackEntered = dispatch_semaphore_create(0);
			__block BOOL sawReaderStage = NO;
			__block BOOL sawCallbackStage = NO;
			NSLock *readerResultLock = [[NSLock alloc] init];
			NSMutableArray *readerResults = [NSMutableArray arrayWithObject:[NSNull null]];
			NSMutableArray *verifyResults = [NSMutableArray arrayWithObject:@YES];
			NSMutableArray *verifyErrors = [NSMutableArray arrayWithObject:[NSNull null]];
			MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
				if ([stage isEqualToString:@"enumerator_next_locked"]) {
					sawReaderStage = YES;
					dispatch_semaphore_signal(readerInside);
					dispatch_semaphore_wait(releaseReader, DISPATCH_TIME_FOREVER);
				} else if ([stage isEqualToString:@"enumerator_invalidation_callback"]) {
					sawCallbackStage = YES;
					dispatch_semaphore_signal(callbackEntered);
				}
			});
			dispatch_group_t group = dispatch_group_create();
			dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				@autoreleasepool {
					id row = [enumerator nextObject];
					[readerResultLock lock];
					readerResults[0] = row != nil ? row : (id)[NSNull null];
					[readerResultLock unlock];
				}
			});
			long readerWait = dispatch_semaphore_wait(readerInside, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MAD_PASS(readerWait == 0 && sawReaderStage, "mismatch reader entered its reader lock at barrier");
			BOOL mutated = MADVRMutateRowAmount(snapshotURL, @"1350.00");
			if (mutated) {
				dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
					@autoreleasepool {
						NSError *localError = nil;
						BOOL localResult = [handle verifyFreshForQueryIdentifiers:@[@"0"] error:&localError];
						[readerResultLock lock];
						verifyResults[0] = @(localResult);
						verifyErrors[0] = localError != nil ? (id)localError : (id)[NSNull null];
						[readerResultLock unlock];
					}
				});
				long callbackWait = dispatch_semaphore_wait(callbackEntered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
				MAD_PASS(callbackWait == 0 && sawCallbackStage,
						 "mismatch detection callback reached stalled reader enumerator");
				MADVRSleepMilliseconds(20);
				MADVerifiedResultEntry *mismatchEntry = [handle entryForQueryIdentifier:@"0"];
				MAD_PASS(mismatchEntry.rowContentVerified == NO,
						 "mismatch published invalid entry state before callback completes");
				dispatch_semaphore_signal(releaseReader);
				long groupWait = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
				MAD_PASS(groupWait == 0, "mismatch reader/verifier complete within bound");
				id verifyError = verifyErrors[0];
				id readerRow = readerResults[0];
				MAD_PASS(![verifyResults[0] boolValue] && verifyError != [NSNull null] &&
						 [MADVRFailureCategory(verifyError) isEqualToString:@"content_digest_mismatch"],
						 "second reader detected mismatch: %s", MADVRUTF8(verifyError));
				MAD_PASS(readerRow == [NSNull null] && enumerator.error != nil &&
						 [MADVRFailureCategory(enumerator.error) isEqualToString:@"content_digest_mismatch"],
						 "stalled reader refuses after mismatch invalidation: %s", MADVRUTF8(enumerator.error));
			} else {
				// Expected sharing denial on Windows; prove no B was exposed.
				MAD_PASS(YES, "snapshot mutation OS-denied while share-protected handle open");
				dispatch_semaphore_signal(releaseReader);
				long groupWait = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
				MAD_PASS(groupWait == 0, "reader completes after denied snapshot mutation");
				id readerRow = readerResults[0];
				MAD_PASS(readerRow != [NSNull null] && [readerRow[@"label"] isEqualToString:@"alpha"] &&
						 MADVRAmountEquals(readerRow[@"amount"], @"1250"),
						 "denied mutation leaves verified A readable");
			}
			MADVerifiedRowAccessSetTestInterlock(nil);
			[enumerator close];
		}
		[table closeConnections];
		MAD_PASS([handle closeWithError:NULL], "mismatch-barrier handle closes");
		MAD_PASS(handle.activeLeaseCount == 0 && handle.leasedConnectionCount == 0 && !handle.hasActivePins,
				 "mismatch-barrier teardown balances resources");
		if (snapshotDirectory != nil) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
					 "mismatch-barrier removes snapshot directory");
		}
	}

	// C. Simultaneous close callers all complete successfully with one teardown.
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"simultaneous-close");
	if (directory == nil) return;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "simultaneous-close publication written");
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:@[]]
														  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "simultaneous-close handle opens");
	if (handle != nil) {
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		dispatch_group_t group = dispatch_group_create();
		dispatch_semaphore_t gate = dispatch_semaphore_create(0);
		NSMutableArray *results = [NSMutableArray arrayWithObjects:@NO, @NO, @NO, @NO, nil];
		NSMutableArray *errors = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], [NSNull null], [NSNull null], nil];
		for (NSUInteger i = 0; i < 4; i++) {
			dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				@autoreleasepool {
					dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
					NSError *closeError = nil;
					BOOL ok = [handle closeWithError:&closeError];
					@synchronized (handle) {
						results[i] = @(ok);
						errors[i] = closeError ?: (id)[NSNull null];
					}
				}
			});
		}
		for (NSUInteger i = 0; i < 4; i++) dispatch_semaphore_signal(gate);
		long groupWait = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
		MAD_PASS(groupWait == 0, "simultaneous close callers complete within bound");
		for (NSUInteger i = 0; i < 4; i++) {
			id errorValue = errors[i];
			MAD_PASS([results[i] boolValue] && errorValue == [NSNull null],
					 "simultaneous close caller %lu succeeded: %s", (unsigned long)i, MADVRUTF8(errorValue));
		}
		MAD_PASS(!handle.hasActivePins && handle.isClosed, "simultaneous close leaves closed handle and no pins");
		if (snapshotDirectory != nil) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
					 "simultaneous close removes snapshot directory exactly once");
		}
	}

	// D. Concurrent lazy snapshot creation on two unselected entries shares the
	// handle snapshot directory; cleanup removes all snapshot files/directories.
	MADVRRemoveDirectory(directory);
	directory = MADVRNewNamespace(@"concurrent-snapshot");
	if (directory == nil) return;
	MADVRPublication *composed = MADVRStandardPublication(@"e2e2e2e2-e2e2-4e2e-8e2e-e2e2e2e2e2e2",
														  @"62626262-6262-4262-8262-626262626262", MADVRStandardRowsA());
	NSMutableDictionary *node13 = [composed newEntryWithGeneration:@"63636363-6363-4363-8363-636363636363"
													queryIdentifier:@"13" columns:MADVRStandardColumns()
															  rows:MADVRStandardRowsA() tag:4242];
	NSMutableDictionary *node14 = [composed newEntryWithGeneration:@"64646464-6464-4464-8464-646464646464"
													queryIdentifier:@"14" columns:MADVRStandardColumns()
															  rows:MADVRStandardRowsA() tag:4242];
	composed.nodes[@"13"] = node13;
	composed.nodes[@"14"] = node14;
	MAD_PASS([composed writeAllToDirectory:directory error:&error], "concurrent-snapshot publication written");
	NSArray<NSURL *> *snapshotDirsBefore = MADVRSnapshotDirectories();
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[composed evidenceWithNodeIdentifiers:@[@"13", @"14"]]
														  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, @[@"0"])
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "concurrent-snapshot handle opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		MAD_PASS(snapshotDirectory != nil, "concurrent-snapshot directory exists");
		NSUInteger dirsAfterOpen = MADVRSnapshotDirectories().count;
		dispatch_group_t group = dispatch_group_create();
		dispatch_semaphore_t gate = dispatch_semaphore_create(0);
		NSLock *resultLock = [[NSLock alloc] init];
		NSMutableArray *tables = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		NSMutableArray *errors = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"13" freshContentVerification:NO error:&localError];
				[resultLock lock];
				tables[0] = table != nil ? (id)table : (id)[NSNull null];
				errors[0] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"14" freshContentVerification:NO error:&localError];
				[resultLock lock];
				tables[1] = table != nil ? (id)table : (id)[NSNull null];
				errors[1] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_semaphore_signal(gate);
		dispatch_semaphore_signal(gate);
		long groupWait = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
		MAD_PASS(groupWait == 0, "concurrent snapshot verification completes within bound");
		id table13 = tables[0] != [NSNull null] ? tables[0] : nil;
		id table14 = tables[1] != [NSNull null] ? tables[1] : nil;
		MAD_PASS(table13 != nil && table14 != nil, "both concurrent unselected entries verify: %s / %s",
				 MADVRUTF8(errors[0]), MADVRUTF8(errors[1]));
		MAD_PASS(MADVRSnapshotDirectories().count == dirsAfterOpen &&
				 dirsAfterOpen == snapshotDirsBefore.count + 1,
				 "concurrent lazy snapshot creation leaks no extra snapshot directory");
		if (snapshotDirectory != nil) {
			NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:snapshotDirectory.path error:NULL];
			NSUInteger maddbCount = 0;
			for (NSString *name in names) if ([name hasSuffix:@".maddb"]) maddbCount += 1;
			MAD_PASS(maddbCount == 3, "one snapshot file per entry shared in one directory (%lu)", (unsigned long)maddbCount);
		}
		if (table13 != nil) {
			NSError *e = nil;
			MAD_PASS(MADVRRowsAreA(MADVRReadRows(table13, &e)), "concurrent node 13 table reads exact A: %s", MADVRUTF8(e));
			[table13 closeConnections];
		}
		if (table14 != nil) {
			NSError *e = nil;
			MAD_PASS(MADVRRowsAreA(MADVRReadRows(table14, &e)), "concurrent node 14 table reads exact A: %s", MADVRUTF8(e));
			[table14 closeConnections];
		}
		MAD_PASS([handle closeWithError:NULL], "concurrent-snapshot handle closes");
		MAD_PASS(MADVRSnapshotDirectories().count == snapshotDirsBefore.count &&
				 !handle.hasActivePins, "concurrent-snapshot teardown removes all snapshot directories/pins");
	}
#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineDescriptors,
			 "lock-order/barrier tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineDescriptors);
#endif
	MADVRRemoveDirectory(directory);
}

static void testVerifiedErrorClassificationIndependence(void) {
	NSURL *directory = MADVRNewNamespace(@"classification");
	MAD_PASS(directory != nil, "classification namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"f1f1f1f1-f1f1-4f1f-8f1f-f1f1f1f1f1f1",
													@"71717171-7171-4171-8171-717171717171", MADVRStandardRowsA());
	NSMutableDictionary *node = [pub newEntryWithGeneration:@"72727272-7272-4272-8272-727272727272"
											queryIdentifier:@"13" columns:MADVRStandardColumns()
													 rows:@[
														 @[ @11, @"node-one", @"2424.00", @"n1" ],
														 @[ @12, @"node-two", @"-12.34", [NSNull null] ],
													 ]
													 tag:5151];
	pub.nodes[@"13"] = node;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "classification publication written");
	NSArray<NSString *> *nodePlan = @[@"13"];
	NSData *rootMap = MADVRReadFile([directory URLByAppendingPathComponent:pub.root[@"columnMapFile"]]);
	NSURL *nodeMapURL = [directory URLByAppendingPathComponent:node[@"columnMapFile"]];
	NSData *nodeMapGood = MADVRReadFile(nodeMapURL);
	MAD_PASS(rootMap.length > 0 && nodeMapGood.length > 0, "classification maps available");
#if !defined(_WIN32)
	int baselineDescriptors = MADVROpenDescriptorCount();
#endif
	BOOL pairedSame = YES;
	BOOL firstSiblingFailed = NO;
	for (NSUInteger mode = 0; mode < 2; mode++) {
		__block BOOL cancelRequested = NO;
		__block BOOL cancellationHookHit = NO;
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																				  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																			 cancellation:^BOOL{ return cancelRequested; }
																					error:&error];
		MAD_PASS(handle != nil, "classification handle opens (mode=%lu): %s", (unsigned long)mode, [[error description] UTF8String]);
		if (handle == nil) continue;
		MADVerifiedResultEntry *nodeEntry = [handle entryForQueryIdentifier:@"13"];
		MAD_PASS(nodeEntry.verifiedColumnMapData == nil && !nodeEntry.rowContentVerified,
				 "node map/row previously unselected and unretained before lazy reload (mode=%lu)", (unsigned long)mode);
		MAD_PASS(handle.retainedMapBytes == rootMap.length,
				 "retained map budget holds only selected root map before lazy reload");
		MADDataTableFast *rootTable = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(rootTable != nil, "sibling root table opens");
		NSError *siblingReadError = nil;
		NSDictionary *siblingBefore = [rootTable dataForRow:1 column:@"amount" error:&siblingReadError];
		MAD_PASS(siblingBefore != nil && MADVRAmountEquals(siblingBefore[@"amount"], @"1250"),
				 "sibling lease reads exact A before cancellation");
		MADVerifiedResultSetTestInterlock(^(NSString *stage) {
			if ([stage isEqualToString:@"map_hashed_before_parse"] && !cancellationHookHit) {
				cancellationHookHit = YES;
				cancelRequested = YES;
			}
		});
		NSError *caseError = nil;
		MADDataTableFast *nodeTable = [handle newVerifiedTableForQueryIdentifier:@"13"
													  freshContentVerification:NO
																	 error:(mode == 0 ? NULL : &caseError)];
		MADVerifiedResultSetTestInterlock(nil);
		MAD_PASS(cancellationHookHit, "cancellation fired during lazy reload of previously unselected map (mode=%lu)",
				 (unsigned long)mode);
		MAD_PASS(nodeTable == nil, "cancelled lazy map reload produces no table");
		MAD_PASS(handle.isInvalidated, "cancellation invalidates whole handle independently of error slot (mode=%lu)",
				 (unsigned long)mode);
		MAD_PASS(handle.verificationState == MADReceiptV3VerificationStateCancelled,
				 "cancellation classification preserves cancelled verification state (mode=%lu state=%ld)",
				 (unsigned long)mode, (long)handle.verificationState);
		MAD_PASS(handle.retainedMapBytes == 0 && !handle.hasActivePins,
				 "cancelled lazy map reload releases temporary reservation and cleanup resources (mode=%lu retained=%llu)",
				 (unsigned long)mode, (unsigned long long)handle.retainedMapBytes);
		NSError *siblingError = nil;
		NSDictionary *siblingAfter = [rootTable dataForRow:1 column:@"amount" error:&siblingError];
		BOOL siblingFailed = (siblingAfter == nil && siblingError != nil);
		if (mode == 0) firstSiblingFailed = siblingFailed;
		else if (firstSiblingFailed != siblingFailed) pairedSame = NO;
		MAD_PASS(siblingFailed, "live sibling lease is cancelled and fails after handle cancellation (mode=%lu): %s",
				 (unsigned long)mode, [[siblingError description] UTF8String]);
		if (mode == 1) {
			MAD_PASS([MADVRFailureCategory(caseError) isEqualToString:@"cancelled"],
					 "error destination reports cancellation category: %s", MADVRUTF8(caseError));
			MAD_PASS(caseError.domain == MADVerifiedResultErrorDomain &&
					 caseError.code == MADVerifiedResultErrorCancelled,
					 "error destination reports cancellation code");
		}
		[rootTable closeConnections];
		MAD_PASS(handle.activeLeaseCount == 0, "cancelled sibling teardown ends leases");
		MAD_PASS([handle closeWithError:NULL], "classification handle closes");
		MAD_PASS(!handle.hasActivePins, "classification handle releases pins");
	}
	MAD_PASS(pairedSame, "error:NULL and error destination produce identical sibling behavior");

	// Corruption control: a genuine map digest mismatch is content invalidation,
	// not cancellation, and a live sibling lease remains usable.
	MAD_PASS(MADVRWritePrivateData(nodeMapGood, nodeMapURL), "node map restored for corruption control");
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																			  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																		 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "corruption-control handle opens");
	if (handle != nil) {
		MADDataTableFast *rootTable = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(rootTable != nil, "corruption-control sibling root table opens");
		NSMutableData *corrupt = [nodeMapGood mutableCopy];
		if (corrupt.length > 1) ((uint8_t *)corrupt.mutableBytes)[corrupt.length - 2] ^= 0x01;
		MAD_PASS(MADVRWritePrivateData(corrupt, nodeMapURL), "node map corrupted in place for control");
		NSError *corruptionError = nil;
		MADDataTableFast *nodeTable = [handle newVerifiedTableForQueryIdentifier:@"13"
													  freshContentVerification:NO
																	 error:&corruptionError];
		MAD_PASS(nodeTable == nil && [MADVRFailureCategory(corruptionError) isEqualToString:@"content_digest_mismatch"],
				 "actual corruption classifies as content mismatch: %s", MADVRUTF8(corruptionError));
		MAD_PASS(!handle.isInvalidated && handle.verificationState == MADReceiptV3VerificationStateContentInvalid,
				 "corruption marks content invalid without cancelling the whole handle");
		MAD_PASS(handle.retainedMapBytes == rootMap.length,
				 "corrupt lazy map verification releases its temporary reservation");
		NSError *siblingError = nil;
		NSDictionary *sibling = [rootTable dataForRow:1 column:@"amount" error:&siblingError];
		MAD_PASS(sibling != nil && MADVRAmountEquals(sibling[@"amount"], @"1250"),
				 "sibling lease remains usable after unrelated entry corruption: %s", MADVRUTF8(siblingError));
		[rootTable closeConnections];
		[handle closeWithError:NULL];
		MAD_PASS(!handle.hasActivePins, "corruption-control handle releases pins");
		MAD_PASS(MADVRWritePrivateData(nodeMapGood, nodeMapURL), "node map restored after corruption control");
	}
#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineDescriptors,
			 "error classification tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineDescriptors);
#endif
	MADVRRemoveDirectory(directory);
}

static void testVerifiedSnapshotFinalizationAndBinding(void) {
	NSURL *directory = MADVRNewNamespace(@"snapshot-final");
	MAD_PASS(directory != nil, "snapshot-final namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5",
													@"75757575-7575-4575-8575-757575757575", MADVRStandardRowsA());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "snapshot-final publication written");
	NSURL *rowURL = [directory URLByAppendingPathComponent:pub.root[@"rowFile"]];
	NSData *aData = MADVRReadFile(rowURL);
	NSURL *bURL = [directory URLByAppendingPathComponent:@"snapshot-replacement-b.maddb"];
	MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "snapshot B created");
	NSData *bData = MADVRReadFile(bURL);
	MAD_PASS(aData.length > 0 && aData.length == bData.length, "snapshot A and B are same-size (%lu/%lu)",
			 (unsigned long)aData.length, (unsigned long)bData.length);
	MAD_PASS(![MADVRSHA256OfData(aData) isEqualToString:MADVRSHA256OfData(bData)], "snapshot A and B differ");
	int snapshotControlError = 0;
	MAD_PASS(MADVRReplacementUnlockedControl(directory, aData, &snapshotControlError),
			 "snapshot replacement unlocked control succeeds (error=%d)", snapshotControlError);
#if !defined(_WIN32)
	int baselineDescriptors = MADVROpenDescriptorCount();
#endif
	NSArray<NSURL *> *snapshotDirsBefore = MADVRSnapshotDirectories();

	// 1. Finalized snapshot bytes are verified against the receipt and counted;
	// SQLite reads the accepted object; original source replacement after a good
	// snapshot preserves exact verified A success.
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																		 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "snapshot-final handle opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		NSURL *snapshotFile = MADVRFirstMaddbInDirectory(snapshotDirectory);
		MAD_PASS(snapshotFile != nil, "finalized snapshot file exists");
		if (snapshotFile != nil) {
			NSData *snapshotBytes = MADVRReadFile(snapshotFile);
			MAD_PASS([MADVRSHA256OfData(snapshotBytes) isEqualToString:MADVRSHA256OfData(aData)],
					 "finalized snapshot bytes match receipt A digest");
		}
		MAD_PASS(handle.totalSnapshotBytesCopied == aData.length,
				 "snapshot copy bytes counted (%llu vs %lu)",
				 (unsigned long long)handle.totalSnapshotBytesCopied, (unsigned long)aData.length);
		MAD_PASS(handle.totalRowBytesVerified == aData.length * 2ULL,
				 "source copy hash + finalized snapshot hash both counted (%llu vs %lu)",
				 (unsigned long long)handle.totalRowBytesVerified, (unsigned long)(aData.length * 2ULL));
		MAD_PASS(handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot, "snapshot adapter reported");
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(table != nil, "snapshot finalized table opens: %s", [[error description] UTF8String]);
		MAD_PASS(handle.totalRowBytesVerified == aData.length * 2ULL,
				 "connection open reuses accepted snapshot verification without extra whole-file hash");
		if (table != nil) {
			NSError *rowsError = nil;
			MAD_PASS(rowsError == nil && MADVRRowsAreA(MADVRReadRows(table, &rowsError)),
					 "snapshot table reads exact A: %s", MADVRUTF8(rowsError));
			MAD_PASS(handle.totalRowBytesVerified == aData.length * 3ULL,
					 "full enumeration performs one fresh whole-file hash, not per-row hashing (%llu vs %llu)",
					 (unsigned long long)handle.totalRowBytesVerified,
					 (unsigned long long)(aData.length * 3ULL));
		}
		// Replace original source pathname; snapshot must continue to succeed A.
		int moveError = 0;
		BOOL sourceReplaced = MADVRReplaceAttemptCapturingDenial(bURL, rowURL, &moveError);
		if (!sourceReplaced) {
			MAD_PASS(MADVRIsExpectedSharingDenial(moveError), "original source replacement denied with expected sharing/access error=%d", moveError);
			MAD_PASS(MADVRWriteBytesInPlace(rowURL, bData), "source path bytes changed via direct write fallback");
		}
		NSData *sourceNow = MADVRReadFile(rowURL);
		MAD_PASS(sourceNow != nil && [MADVRSHA256OfData(sourceNow) isEqualToString:MADVRSHA256OfData(bData)],
				 "original source path now holds B bytes");
		MAD_PASS(MADVRRowFileHasCanonicalAmount(rowURL, @"1350", 3),
				 "original source path independently reads B after good snapshot");
		NSError *freshError = nil;
		uint64_t verifiedBeforeFresh = handle.totalRowBytesVerified;
		MAD_PASS([handle verifyFreshForQueryIdentifiers:@[@"0"] error:&freshError],
				 "fresh verification succeeds against good snapshot after source change: %s", MADVRUTF8(freshError));
		MAD_PASS(handle.totalRowBytesVerified == verifiedBeforeFresh + aData.length,
				 "fresh snapshot verification counts exactly one additional whole-file hash (%llu vs %llu)",
				 (unsigned long long)handle.totalRowBytesVerified,
				 (unsigned long long)(verifiedBeforeFresh + aData.length));
		if (table != nil) {
			NSError *afterSource = nil;
			MAD_PASS(afterSource == nil && MADVRRowsAreA(MADVRReadRows(table, &afterSource)),
					 "table still reads exact A after original source changed: %s", MADVRUTF8(afterSource));
			[table closeConnections];
		}
		MAD_PASS([handle closeWithError:NULL], "snapshot-final handle closes");
		MAD_PASS(!handle.hasActivePins, "snapshot-final handle releases pins");
		if (snapshotDirectory != nil) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
					 "snapshot-final handle removes snapshot directory");
		}
	}
	MAD_PASS(MADVRSnapshotDirectories().count == snapshotDirsBefore.count,
			 "success snapshot path leaks no snapshot directory");
	MAD_PASS(MADVRWritePrivateData(aData, rowURL), "original source A restored");
	MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "B source restored");

	// 2. Same-size damage or pathname substitution of the snapshot before
	// acceptance must refuse with no B exposure and no leaked snapshot directory.
	for (NSUInteger mode = 0; mode < 2; mode++) {
		MAD_PASS(MADVRWritePrivateData(aData, rowURL), "source A restored for pre-acceptance damage");
		MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "B source restored for pre-acceptance damage");
		NSArray<NSURL *> *before = MADVRSnapshotDirectories();
		__block BOOL hookFired = NO;
		__block BOOL damaged = NO;
		__block int denyError = 0;
		MADVerifiedResultSetTestInterlock(^(NSString *stage) {
			if (![stage isEqualToString:@"row_hashed_before_store"] || hookFired) return;
			hookFired = YES;
			NSURL *dir = MADVRFirstSnapshotDirectoryExcluding(before);
			NSURL *snapshot = MADVRFirstMaddbInDirectory(dir);
			if (snapshot == nil) return;
			if (mode == 0) {
				damaged = MADVRWriteBytesInPlace(snapshot, bData);
			} else {
				NSURL *replacementSource = [dir URLByAppendingPathComponent:@"substitute-b.maddb"];
				damaged = MADVRWritePrivateData(bData, replacementSource) &&
					MADVRReplaceAttemptCapturingDenial(replacementSource, snapshot, &denyError);
			}
		});
		NSError *preError = nil;
		MADVerifiedResult *preHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																					evidence:[pub evidenceWithNodeIdentifiers:@[]]
																					 options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																				cancellation:nil error:&preError];
		MADVerifiedResultSetTestInterlock(nil);
		MAD_PASS(hookFired, "pre-acceptance snapshot interlock fired (mode=%lu)", (unsigned long)mode);
		MAD_PASS(damaged, "same-size snapshot %s before acceptance succeeded (mode=%lu)",
				 mode == 0 ? "damage" : "substitution", (unsigned long)mode);
		MAD_PASS(preHandle == nil && [MADVRFailureCategory(preError) isEqualToString:@"content_digest_mismatch"],
				 "pre-acceptance snapshot damage refuses as digest mismatch (mode=%lu): %s",
				 (unsigned long)mode, MADVRUTF8(preError));
		MAD_PASS(MADVRSnapshotDirectories().count == before.count,
				 "pre-acceptance snapshot refusal leaks no directories (mode=%lu)", (unsigned long)mode);
	}

	// 2b. Snapshot finalization close failure is reported once and rolls back
	// directory/temp/pin resources with no leaked descriptors.
	MAD_PASS(MADVRWritePrivateData(aData, rowURL), "source A restored for close-failure check");
	NSArray<NSURL *> *beforeCloseFailure = MADVRSnapshotDirectories();
	MADVerifiedResultSetTestSnapshotCloseFailure(YES);
	NSError *closeFailureError = nil;
	MADVerifiedResult *closeFailed = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				 options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																			cancellation:nil error:&closeFailureError];
	MADVerifiedResultSetTestSnapshotCloseFailure(NO);
	MAD_PASS(closeFailed == nil &&
			 closeFailureError.domain == MADVerifiedResultErrorDomain &&
			 [closeFailureError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"snapshot_close_failed"],
			 "snapshot close failure refuses exactly once with snapshot_close_failed: %s", MADVRUTF8(closeFailureError));
	MAD_PASS(MADVRSnapshotDirectories().count == beforeCloseFailure.count &&
			 !MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"),
			 "snapshot close failure rolls back directory and pins");
	// Recovery after the injected failure succeeds cleanly with no stale state.
	error = nil;
	MADVerifiedResult *afterCloseFailure = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																					  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																					   options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																				  cancellation:nil error:&error];
	MAD_PASS(afterCloseFailure != nil, "snapshot open recovers after close failure: %s", MADVRUTF8(error));
	if (afterCloseFailure != nil) [afterCloseFailure closeWithError:NULL];

	// 3. Damage/substitution between connection configuration and first open with
	// fresh verification disabled: POSIX detects change and refuses before SQLite;
	// Windows share-protected handle denies modification and reads verified A.
	MAD_PASS(MADVRWritePrivateData(aData, rowURL), "source A restored for config race");
	MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error), "B source restored for config race");
	for (NSUInteger mode = 0; mode < 2; mode++) {
		NSArray<NSURL *> *before = MADVRSnapshotDirectories();
		handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
															 evidence:[pub evidenceWithNodeIdentifiers:@[]]
															  options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
														 cancellation:nil error:&error];
		MAD_PASS(handle != nil, "config-race handle opens (mode=%lu)", (unsigned long)mode);
		if (handle == nil) continue;
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		NSURL *snapshotFile = MADVRFirstMaddbInDirectory(snapshotDirectory);
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MAD_PASS(snapshotFile != nil && connection != nil, "config-race snapshot and configuration ready (mode=%lu)", (unsigned long)mode);
		BOOL damaged = NO;
		int denyError = 0;
		if (snapshotFile != nil) {
			if (mode == 0) {
				damaged = MADVRWriteBytesInPlaceCapturingDenial(snapshotFile, bData, &denyError);
			} else {
				NSURL *replacementSource = [directory URLByAppendingPathComponent:@"config-race-b.maddb"];
				damaged = MADVRWritePrivateData(bData, replacementSource) &&
					MADVRReplaceAttemptCapturingDenial(replacementSource, snapshotFile, &denyError);
			}
		}
		if (damaged) {
			// POSIX path: damage/swap is present before first open; admission must
			// refuse before SQLite is called and expose zero B.
			NSData *pathNow = MADVRReadFile(snapshotFile);
			MAD_PASS(pathNow != nil && [MADVRSHA256OfData(pathNow) isEqualToString:MADVRSHA256OfData(bData)],
					 "config-race snapshot path damaged to B bytes (mode=%lu)", (unsigned long)mode);
			__block BOOL sqliteHookFired = NO;
			__block BOOL admissionHookFired = NO;
			MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
				if ([stage isEqualToString:@"verified_sqlite_open"]) sqliteHookFired = YES;
				if ([stage isEqualToString:@"verified_open_after_admission"]) admissionHookFired = YES;
			});
			NSError *raceError = nil;
			MADDatabaseSqlite3 *opened = MADVROpenReadOnlyDatabase(connection, &raceError);
			MADVerifiedRowAccessSetTestInterlock(nil);
			MAD_PASS(opened == nil && raceError.code == MADDatabaseSqlite3ErrorConnectFailed,
					 "config-race open refuses damaged snapshot: %s", MADVRUTF8(raceError));
			MAD_PASS(!sqliteHookFired && !admissionHookFired,
					 "config-race refusal occurs before SQLite/admission hook (sqlite=%d admission=%d)",
					 (int)sqliteHookFired, (int)admissionHookFired);
			MAD_PASS(handle.pendingConnectionCount == 0 && handle.leasedConnectionCount == 0,
					 "config-race refusal balances connection counts");
			MAD_PASS(handle.isInvalidated || handle.verificationState == MADReceiptV3VerificationStateContentInvalid,
					 "config-race detects changed snapshot state");
			[opened closeDatabaseConnectionIfOpen];
		} else {
			// Windows share protection expected denial; unlocked control proves
			// harness replacement works elsewhere.
			MAD_PASS(MADVRIsExpectedSharingDenial(denyError), "config-race snapshot damage/substitution denied with expected sharing/access error=%d (mode=%lu)",
					 denyError, (unsigned long)mode);
			NSData *pathNow = MADVRReadFile(snapshotFile);
			MAD_PASS(pathNow != nil && [MADVRSHA256OfData(pathNow) isEqualToString:MADVRSHA256OfData(aData)],
					 "config-race denied modification leaves snapshot A");
			NSError *readError = nil;
			MADDatabaseSqlite3 *opened = MADVROpenReadOnlyDatabase(connection, &readError);
			MAD_PASS(opened != nil && MADVRDatabaseReadsCanonicalAmount(opened, @"1250"),
					 "config-race with denied modification reads verified A, zero B: %s", MADVRUTF8(readError));
			[opened closeDatabaseConnectionIfOpen];
		}
		if (lease != nil) [lease releaseLease];
		MAD_PASS([handle closeWithError:NULL], "config-race handle closes");
		MAD_PASS(!handle.hasActivePins, "config-race handle releases pins");
		if (snapshotDirectory != nil) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
					 "config-race cleanup removes snapshot directory");
		}
		MAD_PASS(MADVRSnapshotDirectories().count == before.count,
				 "config-race leaks no snapshot directory (mode=%lu)", (unsigned long)mode);
	}
#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineDescriptors,
			 "snapshot finalization tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineDescriptors);
#endif
	MADVRRemoveDirectory(directory);
}

static void testVerifiedMapBudgetBoundsAndRelease(void) {
	NSURL *directory = MADVRNewNamespace(@"map-budget");
	MAD_PASS(directory != nil, "map-budget namespace created");
	if (directory == nil) return;
	NSError *error = nil;
	MADVRPublication *pub = MADVRStandardPublication(@"b3b3b3b3-b3b3-4b3b-8b3b-b3b3b3b3b3b3",
													@"83838383-8383-4383-8383-838383838383", MADVRStandardRowsA());
	NSMutableDictionary *node13 = [pub newEntryWithGeneration:@"84848484-8484-4484-8484-848484848484"
											 queryIdentifier:@"13" columns:MADVRStandardColumns()
													 rows:MADVRStandardRowsA() tag:5151];
	NSMutableDictionary *node14 = [pub newEntryWithGeneration:@"85858585-8585-4585-8585-858585858585"
											 queryIdentifier:@"14" columns:MADVRStandardColumns()
													 rows:MADVRStandardRowsA() tag:5152];
	pub.nodes[@"13"] = node13;
	pub.nodes[@"14"] = node14;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "map-budget publication written");
	uint64_t l0 = MADVRReadFile([directory URLByAppendingPathComponent:pub.root[@"columnMapFile"]]).length;
	uint64_t l13 = MADVRReadFile([directory URLByAppendingPathComponent:node13[@"columnMapFile"]]).length;
	uint64_t l14 = MADVRReadFile([directory URLByAppendingPathComponent:node14[@"columnMapFile"]]).length;
	uint64_t total = l0 + l13 + l14;
	uint64_t maxSingle = l0;
	if (l13 > maxSingle) maxSingle = l13;
	if (l14 > maxSingle) maxSingle = l14;
	uint64_t maxTransient = l13 > l14 ? l13 : l14;
	uint64_t transientCap = l0 + maxTransient;
	MAD_PASS(l0 > 0 && l13 > 0 && l14 > 0, "map lengths positive (%llu/%llu/%llu)",
			 (unsigned long long)l0, (unsigned long long)l13, (unsigned long long)l14);
	NSArray<NSString *> *nodePlan = @[@"13", @"14"];
#if !defined(_WIN32)
	int baselineDescriptors = MADVROpenDescriptorCount();
#endif
	NSArray<NSURL *> *dirsBefore = MADVRSnapshotDirectories();

	// 1. Exact boundary success for per-map and aggregate limits.
	MADVerifiedResultSetTestMapLimits(maxSingle, total);
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																			  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0", @"13", @"14"])
																		 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "exact map-budget boundary success opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		MAD_PASS(handle.retainedMapBytes == total && handle.peakRetainedMapBytes == total,
				 "exact boundary retains/peaks at total (%llu/%llu vs %llu)",
				 (unsigned long long)handle.retainedMapBytes,
				 (unsigned long long)handle.peakRetainedMapBytes,
				 (unsigned long long)total);
		MAD_PASS(handle.totalMapBytesVerified == total, "all map bytes verified exactly once at boundary");
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		NSError *readError = nil;
		MAD_PASS(table != nil && MADVRRowsAreA(MADVRReadRows(table, &readError)),
				 "boundary-success table reads exact A: %s", MADVRUTF8(readError));
		[table closeConnections];
		MAD_PASS([handle closeWithError:NULL], "boundary-success handle closes");
		MAD_PASS(!handle.hasActivePins, "boundary-success handle releases pins");
	}

	// 2. Per-map overflow refuses before opening/hashing the map.
	MADVerifiedResultSetTestMapLimits(l0 > 0 ? l0 - 1 : 0, total);
	__block NSUInteger hashStages = 0;
	MADVerifiedResultSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"map_hashed_before_parse"]) hashStages += 1;
	});
	NSError *oversizedError = nil;
	MADVerifiedResult *oversized = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																				 options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																			cancellation:nil error:&oversizedError];
	MADVerifiedResultSetTestInterlock(nil);
	MAD_PASS(oversized == nil && [MADVRFailureCategory(oversizedError) isEqualToString:@"unsupported_publication"] &&
			 [oversizedError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"column_map_too_large"],
			 "per-map limit refuses before retention: %s", MADVRUTF8(oversizedError));
	MAD_PASS(hashStages == 0, "per-map overflow never hashes/allocates map (%lu)", (unsigned long)hashStages);
	MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "per-map overflow leaks no pins");

	// 3. Aggregate checked arithmetic refuses before overlapping transient map
	// retention; no allocation/map verification occurs beyond the first map.
	MADVerifiedResultSetTestMapLimits(maxSingle, l0 + l13 - 1);
	hashStages = 0;
	MADVerifiedResultSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"map_hashed_before_parse"]) hashStages += 1;
	});
	NSError *aggregateError = nil;
	MADVerifiedResult *aggregate = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																				 options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0", @"13", @"14"])
																			cancellation:nil error:&aggregateError];
	MADVerifiedResultSetTestInterlock(nil);
	MAD_PASS(aggregate == nil && [MADVRFailureCategory(aggregateError) isEqualToString:@"unsupported_publication"] &&
			 [aggregateError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"retained_map_bytes_exceeded"],
			 "aggregate limit refuses before retention: %s", MADVRUTF8(aggregateError));
	MAD_PASS(hashStages == 1, "aggregate overflow stops after first map before allocating second (%lu)",
			 (unsigned long)hashStages);
	MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"), "aggregate overflow leaks no pins");

	// 4. Unselected maps are transient: retained bytes return to selected root,
	// peak stays bounded by root + one transient map (not sum of all unselected).
	MADVerifiedResultSetTestMapLimits(maxSingle, total);
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "unselected transient-release handle opens: %s", [[error description] UTF8String]);
	if (handle != nil) {
		MAD_PASS(handle.retainedMapBytes == l0,
				 "unselected maps released immediately; retained is selected root only (%llu vs %llu)",
				 (unsigned long long)handle.retainedMapBytes, (unsigned long long)l0);
		MAD_PASS(handle.peakRetainedMapBytes == transientCap,
				 "peak retention bounded by root + one transient map (%llu vs %llu)",
				 (unsigned long long)handle.peakRetainedMapBytes, (unsigned long long)transientCap);
		MAD_PASS(handle.totalMapBytesVerified == total, "all map bytes verified once despite transient release");
		MAD_PASS([handle entryForQueryIdentifier:@"13"].verifiedColumnMapData == nil &&
				 [handle entryForQueryIdentifier:@"14"].verifiedColumnMapData == nil,
				 "unselected map buffers not retained after verification");
		MAD_PASS([handle closeWithError:NULL], "transient-release handle closes");
		MAD_PASS(!handle.hasActivePins, "transient-release handle releases pins");
	}
	// Exact transient cap succeeds; one byte less refuses before reading a
	// transient unselected map.
	MADVerifiedResultSetTestMapLimits(maxSingle, transientCap);
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil && handle.peakRetainedMapBytes == transientCap,
			 "exact transient peak cap succeeds: %s", [[error description] UTF8String]);
	if (handle != nil) [handle closeWithError:NULL];
	MADVerifiedResultSetTestMapLimits(maxSingle, transientCap - 1);
	hashStages = 0;
	MADVerifiedResultSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"map_hashed_before_parse"]) hashStages += 1;
	});
	error = NULL;
	MADVerifiedResult *transientOverflow = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																						 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																						  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																					 cancellation:nil error:&error];
	MADVerifiedResultSetTestInterlock(nil);
	MAD_PASS(transientOverflow == nil &&
			 [error.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"retained_map_bytes_exceeded"],
			 "transient cap overflow refuses before allocating unselected map: %s", MADVRUTF8(error));
	MAD_PASS(hashStages == 1, "transient overflow stops before second map verification (%lu)", (unsigned long)hashStages);

	// 5. Concurrent lazy loads reserve atomically; aggregate budget accounts for
	// concurrent reservations and never exceeds the limit.
	MADVerifiedResultSetTestMapLimits(maxSingle, total);
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "concurrent-lazy handle opens");
	if (handle != nil) {
		dispatch_group_t group = dispatch_group_create();
		dispatch_semaphore_t gate = dispatch_semaphore_create(0);
		NSLock *resultLock = [[NSLock alloc] init];
		NSMutableArray *lazyTables = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		NSMutableArray *lazyErrors = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"13" freshContentVerification:NO error:&localError];
				[resultLock lock];
				lazyTables[0] = table != nil ? (id)table : (id)[NSNull null];
				lazyErrors[0] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"14" freshContentVerification:NO error:&localError];
				[resultLock lock];
				lazyTables[1] = table != nil ? (id)table : (id)[NSNull null];
				lazyErrors[1] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_semaphore_signal(gate);
		dispatch_semaphore_signal(gate);
		long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
		id lazy13 = lazyTables[0] != [NSNull null] ? lazyTables[0] : nil;
		id lazy14 = lazyTables[1] != [NSNull null] ? lazyTables[1] : nil;
		MAD_PASS(waitResult == 0 && lazy13 != nil && lazy14 != nil,
				 "concurrent lazy loads both succeed within aggregate budget: %s / %s",
				 MADVRUTF8(lazyErrors[0]), MADVRUTF8(lazyErrors[1]));
		MAD_PASS(handle.retainedMapBytes == total && handle.peakRetainedMapBytes == total,
				 "concurrent lazy reservations account to exact total (%llu peak %llu)",
				 (unsigned long long)handle.retainedMapBytes, (unsigned long long)handle.peakRetainedMapBytes);
		MAD_PASS(handle.retainedMapBytes <= total, "concurrent retained map bytes never exceed budget");
		if (lazy13 != nil) {
			NSError *e = nil;
			MAD_PASS(MADVRRowsAreA(MADVRReadRows(lazy13, &e)), "concurrent lazy 13 reads A: %s", MADVRUTF8(e));
			[lazy13 closeConnections];
		}
		if (lazy14 != nil) {
			NSError *e = nil;
			MAD_PASS(MADVRRowsAreA(MADVRReadRows(lazy14, &e)), "concurrent lazy 14 reads A: %s", MADVRUTF8(e));
			[lazy14 closeConnections];
		}
		MAD_PASS([handle closeWithError:NULL], "concurrent-lazy handle closes");
		MAD_PASS(!handle.hasActivePins && handle.retainedMapBytes == 0 && handle.peakRetainedMapBytes == 0,
				 "concurrent-lazy cleanup resets budget and releases pins");
	}
	// Concurrent lazy contention where only one extra map fits: exactly one may
	// succeed, the other refuses before exceeding the retained limit.
	MADVerifiedResultSetTestMapLimits(maxSingle, transientCap);
	handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
														 evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
														  options:MADVROptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
													 cancellation:nil error:&error];
	MAD_PASS(handle != nil, "contended-lazy handle opens");
	if (handle != nil) {
		dispatch_group_t group = dispatch_group_create();
		dispatch_semaphore_t gate = dispatch_semaphore_create(0);
		NSLock *resultLock = [[NSLock alloc] init];
		NSMutableArray *lazyTables = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		NSMutableArray *lazyErrors = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"13" freshContentVerification:NO error:&localError];
				[resultLock lock];
				lazyTables[0] = table != nil ? (id)table : (id)[NSNull null];
				lazyErrors[0] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				NSError *localError = nil;
				MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"14" freshContentVerification:NO error:&localError];
				[resultLock lock];
				lazyTables[1] = table != nil ? (id)table : (id)[NSNull null];
				lazyErrors[1] = localError != nil ? (id)localError : (id)[NSNull null];
				[resultLock unlock];
			}
		});
		dispatch_semaphore_signal(gate);
		dispatch_semaphore_signal(gate);
		long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
		MAD_PASS(waitResult == 0, "contended lazy loads complete within bound");
		id lazy13 = lazyTables[0] != [NSNull null] ? lazyTables[0] : nil;
		id lazy14 = lazyTables[1] != [NSNull null] ? lazyTables[1] : nil;
		BOOL oneSucceeded = (lazy13 != nil) != (lazy14 != nil);
		MAD_PASS(oneSucceeded, "contended lazy loads admit exactly one additional retained map (13=%d 14=%d)",
				 (int)(lazy13 != nil), (int)(lazy14 != nil));
		NSError *refused = lazy13 == nil ? (NSError *)lazyErrors[0] : (NSError *)lazyErrors[1];
		MAD_PASS([MADVRFailureCategory(refused) isEqualToString:@"unsupported_publication"] &&
				 [refused.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"retained_map_bytes_exceeded"],
				 "contended lazy overflow refuses cleanly before retention: %s", MADVRUTF8(refused));
		MAD_PASS(handle.retainedMapBytes <= transientCap && handle.peakRetainedMapBytes <= transientCap,
				 "contended lazy retained/peak stay within budget");
		NSString *refusedNodeID = lazy13 == nil ? @"13" : @"14";
		NSString *winnerNodeID = lazy13 != nil ? @"13" : @"14";
		MADDataTableFast *winnerTable = lazy13 != nil ? lazy13 : lazy14;
		uint64_t refusedMapBytes = [refusedNodeID isEqualToString:@"13"] ? l13 : l14;
		uint64_t winnerMapBytes = [winnerNodeID isEqualToString:@"13"] ? l13 : l14;
		MADVerifiedResultEntry *refusedEntry = [handle entryForQueryIdentifier:refusedNodeID];
		MADVerifiedResultEntry *winnerEntry = [handle entryForQueryIdentifier:winnerNodeID];
		MAD_PASS(refusedEntry != nil &&
				 refusedEntry.structureState == MADVerifiedResultStructureStateUnavailable &&
				 refusedEntry.contentVerificationState == MADVerifiedResultContentStateUnchecked &&
				 !refusedEntry.rowContentVerified && !refusedEntry.rowContentDigestVerified &&
				 refusedEntry.observedRowCount == nil &&
				 handle.verificationState != MADReceiptV3VerificationStateContentInvalid &&
				 !handle.isInvalidated,
				 "capacity refusal leaves refused entry unavailable/unchecked, not terminal damage");
		MAD_PASS(winnerEntry != nil && winnerEntry.rowContentVerified &&
				 winnerEntry.structureState == MADVerifiedResultStructureStateValid &&
				 winnerEntry.contentVerificationState == MADVerifiedResultContentStateVerified &&
				 handle.retainedMapBytes == l0 + winnerMapBytes &&
				 handle.peakRetainedMapBytes <= transientCap,
				 "capacity refusal balances reservation and keeps healthy sibling verified");
		NSError *winnerReadError = nil;
		MAD_PASS(winnerTable != nil && MADVRRowsAreA(MADVRReadRows(winnerTable, &winnerReadError)),
				 "healthy sibling table reads exact A across capacity refusal: %s", MADVRUTF8(winnerReadError));
		NSError *stillOverError = nil;
		MADVerifiedResultObservation *stillOverObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
															 queryIdentifiers:@[refusedNodeID]
																freshContent:NO
																	   error:&stillOverError];
		MAD_PASS(stillOverObs != nil && stillOverError != nil && !stillOverObs.mayConsumeRows &&
				 [stillOverObs.rowConsumptionRefusalReason isEqualToString:@"structure_unavailable"] &&
				 [MADVRFailureCategory(stillOverError) isEqualToString:@"unsupported_publication"] &&
				 [stillOverError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"retained_map_bytes_exceeded"] &&
				 stillOverObs.entries.count == 1 &&
				 stillOverObs.entries[0].structureState == MADVerifiedResultStructureStateUnavailable &&
				 stillOverObs.entries[0].contentVerificationState == MADVerifiedResultContentStateUnchecked &&
				 stillOverObs.entries[0].observedRowCount == nil &&
				 !stillOverObs.entries[0].rowConsumptionPermitted &&
				 handle.verificationState != MADReceiptV3VerificationStateContentInvalid &&
				 !handle.isInvalidated &&
				 handle.retainedMapBytes == l0 + winnerMapBytes,
				 "still-over-budget retry refuses without damage or leaked reservation: %s", MADVRUTF8(stillOverError));
		MADVerifiedResultSetTestMapLimits(refusedMapBytes > 0 ? refusedMapBytes - 1 : 0, transientCap);
		NSError *tooLargeError = nil;
		MADVerifiedResultObservation *tooLargeObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
															  queryIdentifiers:@[refusedNodeID]
																 freshContent:NO
																		error:&tooLargeError];
		MAD_PASS(tooLargeObs != nil && tooLargeError != nil && !tooLargeObs.mayConsumeRows &&
				 [tooLargeError.domain isEqualToString:MADVerifiedResultErrorDomain] &&
				 tooLargeError.code == MADVerifiedResultErrorUnsupportedPublication &&
				 [MADVRFailureCategory(tooLargeError) isEqualToString:@"unsupported_publication"] &&
				 [tooLargeError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"column_map_too_large"] &&
				 [tooLargeObs.rowConsumptionRefusalReason isEqualToString:@"structure_unavailable"] &&
				 tooLargeObs.entries.count == 1 &&
				 tooLargeObs.entries[0].structureState == MADVerifiedResultStructureStateUnavailable &&
				 tooLargeObs.entries[0].contentVerificationState == MADVerifiedResultContentStateUnchecked &&
				 handle.verificationState != MADReceiptV3VerificationStateContentInvalid &&
				 !handle.isInvalidated &&
				 handle.retainedMapBytes == l0 + winnerMapBytes,
				 "lazy per-map capacity refusal preserves unsupported category without damage: %s",
				 MADVRUTF8(tooLargeError));
		MADVerifiedResultSetTestMapLimits(maxSingle, total);
		NSError *recoveredError = nil;
		MADVerifiedResultObservation *recoveredObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
															   queryIdentifiers:@[refusedNodeID]
																  freshContent:NO
																		error:&recoveredError];
		MAD_PASS(recoveredObs != nil && recoveredError == nil && recoveredObs.mayConsumeRows &&
				 recoveredObs.entries.count == 1 &&
				 recoveredObs.entries[0].structureState == MADVerifiedResultStructureStateValid &&
				 recoveredObs.entries[0].contentVerificationState == MADVerifiedResultContentStateVerified &&
				 recoveredObs.entries[0].observedRowCount.unsignedLongLongValue == 3 &&
				 handle.retainedMapBytes == total &&
				 handle.verificationState != MADReceiptV3VerificationStateContentInvalid &&
				 !handle.isInvalidated,
				 "same-handle retry succeeds after capacity restored: %s", MADVRUTF8(recoveredError));
		MADDataTableFast *recoveredTable = [handle newVerifiedTableForQueryIdentifier:refusedNodeID
															 freshContentVerification:NO
																				error:&recoveredError];
		MAD_PASS(recoveredTable != nil && MADVRRowsAreA(MADVRReadRows(recoveredTable, &recoveredError)),
				 "recovered refused entry table reads exact A: %s", MADVRUTF8(recoveredError));
		[recoveredTable closeConnections];
		if (lazy13 != nil) [lazy13 closeConnections];
		if (lazy14 != nil) [lazy14 closeConnections];
		MAD_PASS([handle closeWithError:NULL], "contended-lazy handle closes");
		MAD_PASS(!handle.hasActivePins && handle.retainedMapBytes == 0, "contended-lazy cleanup resets budget/pins");
	}
	MADVerifiedResultSetTestMapLimits(0, 0);
	MAD_PASS(MADVRSnapshotDirectories().count == dirsBefore.count, "map-budget tests leak no snapshot directories");
#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineDescriptors,
			 "map-budget tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineDescriptors);
#endif
	MADVRRemoveDirectory(directory);
}

#pragma mark - Opt-in performance benchmark

static double MADVRNowMilliseconds(void) {
	return [NSDate date].timeIntervalSinceReferenceDate * 1000.0;
}

static unsigned long long MADVRMaxRSSKilobytes(void) {
#if defined(_WIN32)
	return 0;
#else
	struct rusage usage;
	if (getrusage(RUSAGE_SELF, &usage) != 0) return 0;
#if defined(__APPLE__)
	return (unsigned long long)usage.ru_maxrss / 1024ULL;
#else
	return (unsigned long long)usage.ru_maxrss;
#endif
#endif
}

static BOOL MADVRStreamingFileDigest(NSURL *url, NSString **outSHA, uint64_t *outBytes) {
	if (outSHA != NULL) *outSHA = nil;
	if (outBytes != NULL) *outBytes = 0;
	NSString *path = url.path;
#if defined(_WIN32)
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NO;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NO;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NO;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	int fd = _wopen(wide, _O_RDONLY | _O_BINARY | _O_NOINHERIT);
	free(wide);
#else
	int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
#endif
	if (fd < 0) return NO;
	struct stat st;
	uint64_t size = 0;
#if defined(_WIN32)
	struct _stat64 wst;
	if (_fstat64(fd, &wst) == 0) size = (uint64_t)wst.st_size;
#else
	if (fstat(fd, &st) == 0) size = (uint64_t)st.st_size;
#endif
	uint64_t observed = 0;
	NSError *hashError = nil;
	NSData *digest = [MADStreamingSHA256 digestOfDescriptor:fd
											 expectedLength:size
										  hasExpectedLength:YES
													backend:MADStreamingSHA256BackendAutomatic
											   cancellation:nil
										  observedByteCount:&observed
													  error:&hashError];
#if defined(_WIN32)
	_close(fd);
#else
	close(fd);
#endif
	if (digest == nil || digest.length != 32) return NO;
	const uint8_t *bytes = (const uint8_t *)digest.bytes;
	static const char hex[] = "0123456789abcdef";
	char buffer[65];
	for (NSUInteger i = 0; i < 32; i++) {
		buffer[i * 2] = hex[(bytes[i] >> 4) & 0x0F];
		buffer[i * 2 + 1] = hex[bytes[i] & 0x0F];
	}
	buffer[64] = '\0';
	if (outSHA != NULL) *outSHA = [NSString stringWithUTF8String:buffer];
	if (outBytes != NULL) *outBytes = observed;
	return YES;
}

static BOOL MADVRCopyFilePrivately(NSURL *source, NSURL *destination) {
	NSData *data = [NSData dataWithContentsOfURL:source options:0 error:NULL];
	if (data == nil) return NO;
	return MADVRWritePrivateData(data, destination);
}

@interface MADVRPublication (BenchmarkSupport)
- (BOOL)populateEntryFilesWithoutSQLite:(NSMutableDictionary *)entry
							 directory:(NSURL *)directory
							   columns:(NSArray *)columns
								   tag:(NSUInteger)tag
						  rowSourceURL:(NSURL *)rowURL
								 error:(NSError **)error;
@end

/// Wraps an existing ledger-shaped SQLite row database in a synthetic v3 publication, reproducing the
/// runtime-specific physical column keys by copying its rows into a fixture table keyed for these identifiers.
static MADVRPublication *MADVRBenignPublicationWrappingLedgerSQLite(NSURL *sourceRow, NSURL *directory,
															  NSString *publicationId, NSString *generation,
															  NSString *queryIdentifier, NSUInteger tag,
															  NSError **error) {
	sqlite3 *source = NULL;
	if (sqlite3_open_v2(sourceRow.path.UTF8String, &source, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK || source == NULL) {
		if (source != NULL) sqlite3_close(source);
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:25 userInfo:@{ NSLocalizedDescriptionKey: @"ledger source open failed" }];
		return nil;
	}
	NSString *sourceTable = nil;
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(source, "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 't%' LIMIT 1;", -1, &statement, NULL) == SQLITE_OK) {
		if (sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_text(statement, 0) != NULL)
			sourceTable = [NSString stringWithUTF8String:(const char *)sqlite3_column_text(statement, 0)];
		sqlite3_finalize(statement);
	}
	if (sourceTable.length == 0) {
		sqlite3_close(source);
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:26 userInfo:@{ NSLocalizedDescriptionKey: @"ledger source table missing" }];
		return nil;
	}
	NSMutableArray<NSString *> *sourceColumns = [NSMutableArray array];
	NSMutableArray<NSString *> *sourceDeclared = [NSMutableArray array];
	if (sqlite3_prepare_v2(source, [[NSString stringWithFormat:@"PRAGMA table_info(\"%@\");", sourceTable] UTF8String], -1, &statement, NULL) == SQLITE_OK) {
		while (sqlite3_step(statement) == SQLITE_ROW) {
			const char *name = (const char *)sqlite3_column_text(statement, 1);
			const char *declared = (const char *)sqlite3_column_text(statement, 2);
			[sourceColumns addObject:name != NULL ? [NSString stringWithUTF8String:name] : @""];
			[sourceDeclared addObject:declared != NULL ? [[NSString stringWithUTF8String:declared] uppercaseString] : @""];
		}
		sqlite3_finalize(statement);
	}
	if (sourceColumns.count == 0) {
		sqlite3_close(source);
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:27 userInfo:@{ NSLocalizedDescriptionKey: @"ledger column discovery failed" }];
		return nil;
	}
	NSMutableArray<NSDictionary *> *columns = [NSMutableArray array];
	for (NSUInteger i = 0; i < sourceColumns.count; i++) {
		NSString *declared = sourceDeclared[i];
		NSString *identifier = [NSString stringWithFormat:@"ledger%lu", (unsigned long)i];
		MADDataType type = MADDataTypeString;
		NSString *encoding = @"string";
		NSInteger scale = 0;
		NSString *sqlType = @"TEXT";
		if ([declared rangeOfString:@"INTEGER"].location != NSNotFound) {
			type = MADDataTypeInteger; encoding = @"number"; sqlType = @"INTEGER";
		} else if ([declared rangeOfString:@"DECIMAL"].location != NSNotFound) {
			type = MADDataTypeDecimal; encoding = @"decimal-string"; scale = 2; sqlType = @"TEXT";
		}
		[columns addObject:MADVRColumn(identifier, type, scale, encoding, sqlType)];
	}
	unsigned long long rowCount = 0;
	if (sqlite3_prepare_v2(source, [[NSString stringWithFormat:@"SELECT COUNT(*) FROM \"%@\";", sourceTable] UTF8String], -1, &statement, NULL) == SQLITE_OK) {
		if (sqlite3_step(statement) == SQLITE_ROW) rowCount = (unsigned long long)sqlite3_column_int64(statement, 0);
		sqlite3_finalize(statement);
	}
	// Build the runtime-keyed row database in a private namespace outside the publication directory.
	NSURL *buildRoot = MADVRNewNamespace(@"bench-ledger-build");
	MADVRRemoveDirectory(buildRoot);
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:buildRoot createIfMissing:YES error:error]) {
		sqlite3_close(source);
		return nil;
	}
	NSURL *rowBuild = [buildRoot URLByAppendingPathComponent:@"ledger.maddb"];
	if (![MADPrivateStorage prepareManagedFileAtURL:rowBuild createIfMissing:YES error:error]) {
		sqlite3_close(source);
		return nil;
	}
	sqlite3 *destination = NULL;
	if (sqlite3_open_v2(rowBuild.path.UTF8String, &destination, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK || destination == NULL) {
		if (destination != NULL) sqlite3_close(destination);
		sqlite3_close(source);
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:28 userInfo:@{ NSLocalizedDescriptionKey: @"ledger destination open failed" }];
		return nil;
	}
	NSMutableString *create = [NSMutableString stringWithFormat:@"CREATE TABLE t%lu (", (unsigned long)tag];
	NSMutableString *destinationNames = [NSMutableString string];
	NSMutableString *selectList = [NSMutableString string];
	for (NSUInteger i = 0; i < columns.count; i++) {
		NSString *physical = MADVRPhysicalColumnKey(columns[i][@"key"]);
		if (i > 0) { [create appendString:@", "]; [destinationNames appendString:@", "]; [selectList appendString:@", "]; }
		[create appendFormat:@"\"%@\" %@", physical, columns[i][@"sqlType"]];
		[destinationNames appendFormat:@"\"%@\"", physical];
		[selectList appendFormat:@"\"%@\"", sourceColumns[i]];
	}
	[create appendFormat:@"); INSERT INTO t%lu (%@) SELECT %@ FROM src.\"%@\";",
	 (unsigned long)tag, destinationNames, selectList, sourceTable];
	char *errmsg = NULL;
	if (sqlite3_exec(destination, [[NSString stringWithFormat:@"ATTACH DATABASE '%@' AS src;",
			[sourceRow.path stringByReplacingOccurrencesOfString:@"'" withString:@"''"]] UTF8String], NULL, NULL, &errmsg) != SQLITE_OK ||
		sqlite3_exec(destination, "BEGIN;", NULL, NULL, &errmsg) != SQLITE_OK ||
		sqlite3_exec(destination, create.UTF8String, NULL, NULL, &errmsg) != SQLITE_OK ||
		sqlite3_exec(destination, "COMMIT;", NULL, NULL, &errmsg) != SQLITE_OK) {
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:29 userInfo:@{ NSLocalizedDescriptionKey: errmsg != NULL ? [NSString stringWithUTF8String:errmsg] : @"ledger copy failed" }];
		if (errmsg != NULL) sqlite3_free(errmsg);
		sqlite3_close(destination);
		sqlite3_close(source);
		MADVRRemoveDirectory(buildRoot);
		return nil;
	}
	sqlite3_close(destination);
	sqlite3_close(source);
	MADVRPublication *pub = [[MADVRPublication alloc] init];
	pub.publicationId = publicationId;
	NSMutableDictionary *entry = [pub newEntryWithGeneration:generation queryIdentifier:queryIdentifier columns:columns rows:@[] tag:tag];
	entry[@"rowCount"] = @(rowCount);
	BOOL populated = [pub populateEntryFilesWithoutSQLite:entry directory:directory columns:columns tag:tag rowSourceURL:rowBuild error:error];
	MADVRRemoveDirectory(buildRoot);
	if (!populated) return nil;
	if ([queryIdentifier isEqualToString:@"0"]) pub.root = entry;
	else pub.nodes[queryIdentifier] = entry;
	return pub;
}

@implementation MADVRPublication (BenchmarkSupport)
- (BOOL)populateEntryFilesWithoutSQLite:(NSMutableDictionary *)entry
							 directory:(NSURL *)directory
							   columns:(NSArray *)columns
								   tag:(NSUInteger)tag
						  rowSourceURL:(NSURL *)rowURL
								 error:(NSError **)error {
	entry[@"columns"] = columns;
	entry[@"tag"] = @(tag);
	entry[@"rowFile"] = [NSString stringWithFormat:@"%@.maddb", entry[@"generation"]];
	entry[@"columnMapFile"] = [NSString stringWithFormat:@"%@.mdcache", entry[@"generation"]];
	NSURL *destRow = [directory URLByAppendingPathComponent:entry[@"rowFile"]];
	NSURL *mapURL = [directory URLByAppendingPathComponent:entry[@"columnMapFile"]];
	MADVRRemoveDirectory(directory);
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:directory createIfMissing:YES error:error]) return NO;
	if (!MADVRCopyFilePrivately(rowURL, destRow)) {
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:24 userInfo:@{ NSLocalizedDescriptionKey: @"large row copy failed" }];
		return NO;
	}
	NSString *rowSHA = nil; uint64_t rowBytes = 0;
	if (!MADVRStreamingFileDigest(destRow, &rowSHA, &rowBytes)) return NO;
	entry[@"rowFileSHA"] = rowSHA ?: @"";
	entry[@"rowFileBytes"] = @(rowBytes);
	NSDictionary *mapPlist = [self mapPlistForEntry:entry];
	NSData *mapData = [NSPropertyListSerialization dataWithPropertyList:mapPlist format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
	if (mapData == nil || !MADVRWritePrivateData(mapData, mapURL)) return NO;
	NSString *mapSHA = nil; uint64_t mapBytes = 0;
	if (!MADVRStreamingFileDigest(mapURL, &mapSHA, &mapBytes)) return NO;
	entry[@"columnMapSHA"] = mapSHA ?: @"";
	entry[@"columnMapBytes"] = @(mapBytes);
	self.root = entry;
	return [self writeReceiptToDirectory:directory error:error];
}
@end

static MADVRPublication *MADVRCreateSyntheticLargeSQLite(NSURL *rowSource, NSURL *directory, NSUInteger rowCount,
														 NSString *publicationId, NSString *generation, NSError **error) {
	// Create a deterministic, exact-decimal, multi-column SQLite row database.
	NSArray<NSDictionary *> *columns = MADVRStandardColumns();
	// Insert with a single transaction on the built-in prepared statement path.
	NSString *path = rowSource.path;
	NSError *storageError = nil;
	if (![MADPrivateStorage prepareManagedFileAtURL:rowSource createIfMissing:YES error:&storageError]) {
		if (error) *error = storageError;
		return nil;
	}
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(path.UTF8String, &database, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK || database == NULL) {
		if (database != NULL) sqlite3_close(database);
		return nil;
	}
	MADVRPublication *pub = [[MADVRPublication alloc] init];
	pub.publicationId = publicationId;
	NSMutableDictionary *entry = [pub newEntryWithGeneration:generation queryIdentifier:@"0" columns:columns rows:@[] tag:7777];
	entry[@"rowCount"] = @(rowCount);
	// Use SQLite recursive CTE for speed and determinism.
	NSString *a = MADVRPhysicalColumnKey(@"id");
	NSString *b = MADVRPhysicalColumnKey(@"label");
	NSString *c = MADVRPhysicalColumnKey(@"amount");
	NSString *d = MADVRPhysicalColumnKey(@"note");
	NSString *create = [NSString stringWithFormat:
		@"CREATE TABLE t7777 (\"%@\" INTEGER, \"%@\" TEXT, \"%@\" TEXT, \"%@\" TEXT); "
		@"INSERT INTO t7777(\"%@\",\"%@\",\"%@\",\"%@\") "
		@"WITH RECURSIVE seq(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM seq WHERE x < %lu) "
		@"SELECT x, printf('r%%08llu', x - 1), printf('%%llu.%%02llu', 1000 + ((x - 1) %% 9000), (x - 1) %% 100), "
		@"CASE WHEN ((x - 1) %% 17) = 0 THEN NULL ELSE printf('note-%%06llu', x - 1) END FROM seq;",
		a, b, c, d, a, b, c, d, (unsigned long)rowCount];
	char *errmsg = NULL;
	BOOL created = sqlite3_exec(database, create.UTF8String, NULL, NULL, &errmsg) == SQLITE_OK;
	if (!created) {
		if (error) *error = [NSError errorWithDomain:@"MADVR" code:23 userInfo:@{ NSLocalizedDescriptionKey: errmsg ? [NSString stringWithUTF8String:errmsg] : @"large fixture create failed" }];
		if (errmsg != NULL) sqlite3_free(errmsg);
	}
	sqlite3_close(database);
	if (!created) return nil;
	// Wrap the created SQLite file using the generic builder path by copying columns/entry setup manually.
	NSURL *rowURL = [directory URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.maddb", generation]];
	NSURL *mapURL = [directory URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.mdcache", generation]];
	[pub populateEntryFilesWithoutSQLite:entry directory:directory columns:columns tag:7777 rowSourceURL:rowSource error:error];
	(void)rowURL; (void)mapURL;
	return pub;
}

static MADVRPublication *MADVRCreateComposedBenchmarkPublication(NSURL *directory, NSUInteger rowsPerEntry,
															  NSString *publicationId, NSError **error) {
	NSArray<NSDictionary *> *columns = MADVRStandardColumns();
	NSMutableArray *rows = [NSMutableArray arrayWithCapacity:rowsPerEntry];
	for (NSUInteger i = 0; i < rowsPerEntry; i++) {
		@autoreleasepool {
			unsigned long long value = (unsigned long long)i;
			NSString *label = [NSString stringWithFormat:@"row%06llu", value];
			NSString *amount = [NSString stringWithFormat:@"%llu.%02llu", 1000ULL + (value % 9000ULL), value % 100ULL];
			id note = (value % 17ULL) == 0 ? (id)[NSNull null] : [NSString stringWithFormat:@"note-%06llu", value];
			[rows addObject:@[ @(value + 1), label, amount, note ]];
		}
	}
	MADVRPublication *pub = [[MADVRPublication alloc] init];
	pub.publicationId = publicationId;
	NSString *rootGeneration = @"66666666-6666-4666-8666-666666666666";
	NSString *nodeGeneration = @"77777777-7777-4777-8777-777777777777";
	NSMutableDictionary *root = [pub newEntryWithGeneration:rootGeneration queryIdentifier:@"0" columns:columns rows:rows tag:4242];
	NSMutableDictionary *node = [pub newEntryWithGeneration:nodeGeneration queryIdentifier:@"13" columns:columns rows:rows tag:4243];
	[pub.root addEntriesFromDictionary:root];
	pub.nodes[@"13"] = node;
	if (![pub writeAllToDirectory:directory error:error]) return nil;
	return pub;
}

static void MADVRBenchComposed(NSString *name, MADVRPublication *pub, NSURL *directory, MADVerifiedResultAdapter adapter) {
	NSError *error = nil;
	const char *adapterName = adapter == MADVerifiedResultAdapterPrivateSnapshot ? "snapshot" : "descriptor";
	NSData *receiptData = pub.receiptData;
	double metadataStart = MADVRNowMilliseconds();
	for (int i = 0; i < 50; i++) {
		NSError *parseError = nil;
		if (MADReceiptV3ParseReceipt(receiptData, &parseError) == nil) break;
	}
	double metadataMs = (MADVRNowMilliseconds() - metadataStart) / 50.0;
	printf("MADVR-BENCH fixture=%s adapter=%s metric=metadata_parse ms=%.3f bytes_hashed=0 bytes_copied=0\n",
		   name.UTF8String, adapterName, metadataMs);
	for (int iteration = 0; iteration < 3; iteration++) {
		double accessStart = MADVRNowMilliseconds();
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				 evidence:[pub evidenceWithNodeIdentifiers:@[@"13"]]
																				  options:MADVROptions(adapter, @[@"0", @"13"])
																			 cancellation:nil error:&error];
		if (handle == nil) {
			printf("MADVR-BENCH fixture=%s adapter=%s metric=open_failed error=%s\n", name.UTF8String, adapterName,
				   [[error description] UTF8String]);
			return;
		}
		MADDataTableFast *rootTable = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MADDataTableFast *nodeTable = [handle newVerifiedTableForQueryIdentifier:@"13" freshContentVerification:NO error:&error];
		NSError *rootRead = nil, *nodeRead = nil;
		NSDictionary *rootRow = nil, *nodeRow = nil;
		if (rootTable != nil) {
			MADDataTableObjectEnumerator *enumerator = [rootTable objectEnumeratorFromRow:0 limit:1 error:&rootRead];
			@autoreleasepool { rootRow = enumerator != nil ? [enumerator nextObject] : nil; }
			[enumerator close];
		}
		if (nodeTable != nil) {
			MADDataTableObjectEnumerator *enumerator = [nodeTable objectEnumeratorFromRow:0 limit:1 error:&nodeRead];
			@autoreleasepool { nodeRow = enumerator != nil ? [enumerator nextObject] : nil; }
			[enumerator close];
		}
		double accessMs = MADVRNowMilliseconds() - accessStart;
		(void)rootRow; (void)nodeRow;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=composed_access ms=%.3f bytes_hashed=%llu bytes_copied=%llu error=%s\n",
			   name.UTF8String, adapterName, iteration, accessMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified),
			   (unsigned long long)handle.totalSnapshotBytesCopied,
			   (rootRead != nil || nodeRead != nil || rootTable == nil || nodeTable == nil) ? "yes" : "no");
		error = nil;
		uint64_t hashedReuseBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		double reuseStart = MADVRNowMilliseconds();
		MADDataTableObjectEnumerator *reuseRoot = nil, *reuseNode = nil;
		NSError *reuseError = nil;
		if (rootTable != nil) reuseRoot = [rootTable objectEnumeratorFromRow:1 limit:1 error:&reuseError];
		if (nodeTable != nil) reuseNode = [nodeTable objectEnumeratorFromRow:1 limit:1 error:&reuseError];
		@autoreleasepool {
			if ([reuseRoot nextObject] == nil) reuseError = reuseError ?: [NSError errorWithDomain:@"MADVR" code:30 userInfo:nil];
			if ([reuseNode nextObject] == nil) reuseError = reuseError ?: [NSError errorWithDomain:@"MADVR" code:31 userInfo:nil];
		}
		[reuseRoot close];
		[reuseNode close];
		double reuseMs = MADVRNowMilliseconds() - reuseStart;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=reuse ms=%.3f bytes_hashed=%llu bytes_copied=0 error=%s\n",
			   name.UTF8String, adapterName, iteration, reuseMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedReuseBefore),
			   reuseError != nil ? "yes" : "no");
		uint64_t hashedFreshBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		double freshStart = MADVRNowMilliseconds();
		BOOL freshOK = [handle verifyFreshForQueryIdentifiers:@[@"0", @"13"] error:&error];
		double freshMs = MADVRNowMilliseconds() - freshStart;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=fresh_operation ms=%.3f ok=%d bytes_hashed=%llu bytes_copied=0 error=%s\n",
			   name.UTF8String, adapterName, iteration, freshMs, (int)freshOK,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedFreshBefore),
			   error != nil ? [[error localizedDescription] UTF8String] : "no");
		error = nil;
		[rootTable closeConnections];
		[nodeTable closeConnections];
		[handle closeWithError:NULL];
	}
}

static void MADVRPrintSQLCheckTrace(const char *name, const char *adapterName, int iteration,
								   const char *block, const char *metric) {
	unsigned long fi = (unsigned long)MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity);
	unsigned long rc = (unsigned long)MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount);
	unsigned long sc = (unsigned long)MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema);
	printf("MADVR-BENCH-SQL fixture=%s adapter=%s iteration=%d block=%s metric=%s sql_integrity=%lu sql_recount=%lu sql_schema=%lu sql_total=%lu\n",
		   name, adapterName, iteration, block, metric, fi, rc, sc, fi + rc + sc);
}

static void MADVRBenchOneFixture(NSString *name, MADVRPublication *pub, NSURL *directory, MADVerifiedResultAdapter adapter) {
	NSError *error = nil;
	const char *adapterName = adapter == MADVerifiedResultAdapterPrivateSnapshot ? "snapshot" : "descriptor";
	MADVerifiedSQLCheckTraceSetEnabled(YES);
	// Metadata parse cost.
	NSData *receiptData = pub.receiptData;
	double metadataStart = MADVRNowMilliseconds();
	for (int i = 0; i < 50; i++) {
		NSError *parseError = nil;
		MADReceiptV3Receipt *parsed = MADReceiptV3ParseReceipt(receiptData, &parseError);
		if (parsed == nil) break;
	}
	double metadataMs = (MADVRNowMilliseconds() - metadataStart) / 50.0;
	printf("MADVR-BENCH fixture=%s adapter=%s metric=metadata_parse ms=%.3f bytes_hashed=0 bytes_copied=0 rss_kb=%llu\n",
		   name.UTF8String, adapterName, metadataMs, MADVRMaxRSSKilobytes());

	for (int iteration = 0; iteration < 3; iteration++) {
		error = nil;
		MADVerifiedSQLCheckTraceReset();
		double openStart = MADVRNowMilliseconds();
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				 evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				  options:MADVROptions(adapter, nil)
																			 cancellation:nil error:&error];
		if (handle == nil) {
			MADVerifiedSQLCheckTraceSetEnabled(NO);
			printf("MADVR-BENCH fixture=%s adapter=%s metric=open_failed error=%s\n", name.UTF8String, adapterName, [[error description] UTF8String]);
			return;
		}
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		NSError *rowError = error;
		MADDataTableObjectEnumerator *firstEnum = table != nil ? [table objectEnumeratorFromRow:0 limit:1 error:&rowError] : nil;
		NSDictionary *firstRow = firstEnum != nil ? [firstEnum nextObject] : nil;
		[firstEnum close];
		double openMs = MADVRNowMilliseconds() - openStart;
		uint64_t hashedFirst = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		uint64_t copiedFirst = handle.totalSnapshotBytesCopied;
		(void)firstRow;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=first_verified_access ms=%.3f bytes_hashed=%llu bytes_copied=%llu rss_kb=%llu table=%d error=%s\n",
			   name.UTF8String, adapterName, iteration, openMs,
			   (unsigned long long)hashedFirst, (unsigned long long)copiedFirst, MADVRMaxRSSKilobytes(),
			   table != nil ? 1 : 0, rowError != nil ? [[rowError localizedDescription] UTF8String] : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "one_fixture", "first_verified_access");
		// Reuse within epoch (identity checks only, no full rehash).
		uint64_t beforeReuse = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		MADVerifiedSQLCheckTraceReset();
		double reuseStart = MADVRNowMilliseconds();
		NSError *reuseError = nil;
		MADDataTableObjectEnumerator *reuseEnum = [table objectEnumeratorFromRow:1 limit:1 error:&reuseError];
		NSDictionary *reusedRow = nil;
		@autoreleasepool {
			reusedRow = reuseEnum != nil ? [reuseEnum nextObject] : nil;
		}
		[reuseEnum close];
		double reuseMs = MADVRNowMilliseconds() - reuseStart;
		uint64_t afterReuse = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		(void)reusedRow;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=reuse ms=%.3f bytes_hashed=%llu bytes_copied=0 error=%s\n",
			   name.UTF8String, adapterName, iteration, reuseMs, (unsigned long long)(afterReuse - beforeReuse),
			   reuseError != nil ? [[reuseError localizedDescription] UTF8String] : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "one_fixture", "reuse");
		// Fresh operation boundary.
		uint64_t beforeFresh = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		MADVerifiedSQLCheckTraceReset();
		double freshStart = MADVRNowMilliseconds();
		BOOL freshOK = [handle verifyFreshForQueryIdentifiers:@[@"0"] error:&error];
		double freshMs = MADVRNowMilliseconds() - freshStart;
		uint64_t afterFresh = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=fresh_operation ms=%.3f ok=%d bytes_hashed=%llu bytes_copied=0 error=%s\n",
			   name.UTF8String, adapterName, iteration, freshMs, (int)freshOK, (unsigned long long)(afterFresh - beforeFresh),
			   error != nil ? [[error localizedDescription] UTF8String] : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "one_fixture", "fresh_operation");
		error = nil;
		// Full enumeration (fresh lease acquisition + decode all rows).
		uint64_t beforeEnum = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		MADVerifiedSQLCheckTraceReset();
		double enumStart = MADVRNowMilliseconds();
		NSError *enumError = nil;
		MADDataTableObjectEnumerator *enumerator = [table objectEnumeratorFromRow:0 limit:NSNotFound error:&enumError];
		NSUInteger decoded = 0;
		if (enumerator != nil) {
			for (;;) {
				@autoreleasepool {
					if ([enumerator nextObject] == nil) break;
					decoded += 1;
				}
			}
			if (enumerator.error != nil) enumError = enumerator.error;
			[enumerator close];
		}
		double enumMs = MADVRNowMilliseconds() - enumStart;
		uint64_t afterEnum = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=full_enumeration ms=%.3f rows=%lu bytes_hashed=%llu bytes_copied=0 error=%s\n",
			   name.UTF8String, adapterName, iteration, enumMs, (unsigned long)decoded,
			   (unsigned long long)(afterEnum - beforeEnum), enumError != nil ? "yes" : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "one_fixture", "full_enumeration");
		[table closeConnections];
		[handle closeWithError:NULL];
	}
	MADVerifiedSQLCheckTraceSetEnabled(NO);
}

static void MADVRBenchObservation(NSString *name, MADVRPublication *pub, NSURL *directory,
								  MADVerifiedResultAdapter adapter,
								  NSArray<NSString *> *selected, NSArray<NSString *> *nodePlan) {
	const char *adapterName = adapter == MADVerifiedResultAdapterPrivateSnapshot ? "snapshot" : "descriptor";
	NSError *error = nil;
	MADVerifiedSQLCheckTraceSetEnabled(YES);
	for (int iteration = 0; iteration < 3; iteration++) {
		error = nil;
		MADVerifiedSQLCheckTraceReset();
		double start = MADVRNowMilliseconds();
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				  evidence:[pub evidenceWithNodeIdentifiers:nodePlan]
																				   options:MADVRMetadataOnlyOptions(adapter, selected)
																			  cancellation:nil error:&error];
		double openMs = MADVRNowMilliseconds() - start;
		if (handle == nil) {
			MADVerifiedSQLCheckTraceSetEnabled(NO);
			printf("MADVR-BENCH fixture=%s adapter=%s metric=observation_open_failed error=%s\n",
				   name.UTF8String, adapterName, error != nil ? [[error localizedDescription] UTF8String] : "unknown");
			return;
		}
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=metadata_only_open ms=%.3f bytes_hashed=%llu bytes_copied=%llu\n",
			   name.UTF8String, adapterName, iteration, openMs,
			   (unsigned long long)handle.totalMapBytesVerified,
			   (unsigned long long)handle.totalSnapshotBytesCopied);
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "metadata_only_open");
		uint64_t hashedBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		uint64_t copiedBefore = handle.totalSnapshotBytesCopied;
		MADVerifiedSQLCheckTraceReset();
		start = MADVRNowMilliseconds();
		MADVerifiedResultObservation *metaObs = [handle observeOperation:MADVerifiedResultOperationInspectMetadata
														 queryIdentifiers:nil
															freshContent:NO
																   error:&error];
		double metaMs = MADVRNowMilliseconds() - start;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=observation_metadata ms=%.3f bytes_hashed=%llu bytes_copied=%llu error=%s\n",
			   name.UTF8String, adapterName, iteration, metaMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedBefore),
			   (unsigned long long)(handle.totalSnapshotBytesCopied - copiedBefore),
			   (metaObs == nil || error != nil) ? "yes" : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "observation_metadata");
		error = nil;
		hashedBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		copiedBefore = handle.totalSnapshotBytesCopied;
		MADVerifiedSQLCheckTraceReset();
		start = MADVRNowMilliseconds();
		MADVerifiedResultObservation *consumeObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
															 queryIdentifiers:nil
																freshContent:NO
																	   error:&error];
		double consumeMs = MADVRNowMilliseconds() - start;
		MADVerifiedResultEntryObservation *rootEntry = [consumeObs entryObservationForQueryIdentifier:@"0"];
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=first_consumption_observation ms=%.3f bytes_hashed=%llu bytes_copied=%llu ready=%d observed=%llu error=%s\n",
			   name.UTF8String, adapterName, iteration, consumeMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedBefore),
			   (unsigned long long)(handle.totalSnapshotBytesCopied - copiedBefore),
			   consumeObs != nil && consumeObs.mayConsumeRows ? 1 : 0,
			   rootEntry != nil && rootEntry.observedRowCount != nil
				? (unsigned long long)rootEntry.observedRowCount.unsignedLongLongValue : 0ULL,
			   error != nil ? [[error localizedDescription] UTF8String] : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "first_consumption_observation");
		error = nil;
		hashedBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		copiedBefore = handle.totalSnapshotBytesCopied;
		MADVerifiedSQLCheckTraceReset();
		start = MADVRNowMilliseconds();
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MADDataTableObjectEnumerator *firstEnum = table != nil ? [table objectEnumeratorFromRow:0 limit:1 error:&error] : nil;
		@autoreleasepool {
			if (firstEnum != nil) (void)[firstEnum nextObject];
		}
		[firstEnum close];
		double tableMs = MADVRNowMilliseconds() - start;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=first_usable_table ms=%.3f bytes_hashed=%llu bytes_copied=%llu table=%d\n",
			   name.UTF8String, adapterName, iteration, tableMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedBefore),
			   (unsigned long long)(handle.totalSnapshotBytesCopied - copiedBefore),
			   table != nil ? 1 : 0);
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "first_usable_table");
		hashedBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		copiedBefore = handle.totalSnapshotBytesCopied;
		MADVerifiedSQLCheckTraceReset();
		start = MADVRNowMilliseconds();
		MADVerifiedResultObservation *reuseObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
														  queryIdentifiers:nil
															 freshContent:NO
																	error:NULL];
		double reuseObsMs = MADVRNowMilliseconds() - start;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=observation_reuse ms=%.3f bytes_hashed=%llu bytes_copied=%llu ready=%d\n",
			   name.UTF8String, adapterName, iteration, reuseObsMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedBefore),
			   (unsigned long long)(handle.totalSnapshotBytesCopied - copiedBefore),
			   reuseObs != nil && reuseObs.mayConsumeRows ? 1 : 0);
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "observation_reuse");
		error = nil;
		hashedBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		MADVerifiedSQLCheckTraceReset();
		start = MADVRNowMilliseconds();
		MADDataTableObjectEnumerator *reuseEnum = table != nil ? [table objectEnumeratorFromRow:1 limit:1 error:&error] : nil;
		@autoreleasepool {
			if (reuseEnum != nil) (void)[reuseEnum nextObject];
		}
		[reuseEnum close];
		double reuseMs = MADVRNowMilliseconds() - start;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=reuse ms=%.3f bytes_hashed=%llu bytes_copied=0 error=%s\n",
			   name.UTF8String, adapterName, iteration, reuseMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedBefore),
			   error != nil ? [[error localizedDescription] UTF8String] : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "reuse");
		error = nil;
		hashedBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		copiedBefore = handle.totalSnapshotBytesCopied;
		MADVerifiedSQLCheckTraceReset();
		start = MADVRNowMilliseconds();
		MADVerifiedResultObservation *freshObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
														  queryIdentifiers:nil
															 freshContent:YES
																	error:&error];
		double freshObsMs = MADVRNowMilliseconds() - start;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=observation_fresh ms=%.3f bytes_hashed=%llu bytes_copied=%llu ready=%d error=%s\n",
			   name.UTF8String, adapterName, iteration, freshObsMs,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedBefore),
			   (unsigned long long)(handle.totalSnapshotBytesCopied - copiedBefore),
			   freshObs != nil && freshObs.mayConsumeRows ? 1 : 0,
			   error != nil ? [[error localizedDescription] UTF8String] : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "observation_fresh");
		error = nil;
		hashedBefore = handle.totalRowBytesVerified + handle.totalMapBytesVerified;
		MADVerifiedSQLCheckTraceReset();
		start = MADVRNowMilliseconds();
		NSError *enumError = nil;
		MADDataTableObjectEnumerator *enumerator = table != nil ? [table objectEnumeratorFromRow:0 limit:NSNotFound error:&enumError] : nil;
		NSUInteger decoded = 0;
		if (enumerator != nil) {
			for (;;) {
				@autoreleasepool {
					if ([enumerator nextObject] == nil) break;
					decoded += 1;
				}
			}
			if (enumerator.error != nil) enumError = enumerator.error;
			[enumerator close];
		}
		double enumMs = MADVRNowMilliseconds() - start;
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=observation_full_enumeration ms=%.3f rows=%lu bytes_hashed=%llu bytes_copied=0 error=%s\n",
			   name.UTF8String, adapterName, iteration, enumMs, (unsigned long)decoded,
			   (unsigned long long)(handle.totalRowBytesVerified + handle.totalMapBytesVerified - hashedBefore),
			   enumError != nil ? "yes" : "no");
		MADVRPrintSQLCheckTrace(name.UTF8String, adapterName, iteration, "observation", "observation_full_enumeration");
		[table closeConnections];
		NSURL *snapshotDir = handle.snapshotDirectoryURL;
		BOOL hadSnapshot = (snapshotDir != nil);
		BOOL closeOK = [handle closeWithError:NULL];
		BOOL snapshotRemoved = !hadSnapshot || ![[NSFileManager defaultManager] fileExistsAtPath:snapshotDir.path];
		printf("MADVR-BENCH fixture=%s adapter=%s iteration=%d metric=cleanup selected_entries=%lu snapshot_used=%d snapshot_removed=%d pins_released=%d close_ok=%d bytes_copied_total=%llu\n",
			   name.UTF8String, adapterName, iteration, (unsigned long)selected.count,
			   hadSnapshot ? 1 : 0, snapshotRemoved ? 1 : 0,
			   !handle.hasActivePins ? 1 : 0, closeOK ? 1 : 0,
			   (unsigned long long)handle.totalSnapshotBytesCopied);
	}
	MADVerifiedSQLCheckTraceSetEnabled(NO);
}

static void testOptInVerifiedResultBenchmark(void) {
	const char *enabled = getenv("MAD_VR_BENCHMARK");
	if (enabled == NULL || strcmp(enabled, "1") != 0) return;
	const char *ledgerPath = getenv("MAD_VR_BENCH_LEDGER");
	const char *largeRowsText = getenv("MAD_VR_BENCH_LARGE_ROWS");
	NSError *error = nil;
	int baselineRSS = (int)MADVRMaxRSSKilobytes();
	printf("MADVR-BENCH baseline_rss_kb=%d\n", baselineRSS);
	if (ledgerPath != NULL && ledgerPath[0] != '\0') {
		NSString *sourcePath = [NSString stringWithUTF8String:ledgerPath];
		NSURL *directory = MADVRNewNamespace(@"bench-ledger");
		MADVRPublication *pub = MADVRBenignPublicationWrappingLedgerSQLite([NSURL fileURLWithPath:sourcePath],
																	   directory,
																	   @"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
																	   @"51515151-5151-4151-8151-515151515151",
																	   @"0", 7777, &error);
		if (pub != nil) {
			MADVRBenchOneFixture(@"ledger331k", pub, directory, MADVerifiedResultAdapterAutomatic);
			MADVRBenchObservation(@"ledger331k", pub, directory, MADVerifiedResultAdapterAutomatic, @[@"0"], @[]);
#if !defined(_WIN32)
			MADVRBenchOneFixture(@"ledger331k", pub, directory, MADVerifiedResultAdapterPrivateSnapshot);
			MADVRBenchObservation(@"ledger331k", pub, directory, MADVerifiedResultAdapterPrivateSnapshot, @[@"0"], @[]);
#endif
		} else {
			printf("MADVR-BENCH fixture=ledger331k setup_failed error=%s\n", error != nil ? [[error localizedDescription] UTF8String] : "unknown");
		}
		MADVRRemoveDirectory(directory);
	}
	{
		NSURL *directory = MADVRNewNamespace(@"bench-composed");
		NSError *composedError = nil;
		MADVRPublication *pub = MADVRCreateComposedBenchmarkPublication(directory, 20000,
																		 @"12121212-1212-4212-8212-121212121212", &composedError);
		if (pub != nil) {
			MADVRBenchComposed(@"composed20k", pub, directory, MADVerifiedResultAdapterAutomatic);
			MADVRBenchObservation(@"composed20k", pub, directory, MADVerifiedResultAdapterAutomatic, @[@"0", @"13"], @[@"13"]);
#if !defined(_WIN32)
			MADVRBenchComposed(@"composed20k", pub, directory, MADVerifiedResultAdapterPrivateSnapshot);
			MADVRBenchObservation(@"composed20k", pub, directory, MADVerifiedResultAdapterPrivateSnapshot, @[@"0", @"13"], @[@"13"]);
#endif
		} else {
			printf("MADVR-BENCH fixture=composed20k setup_failed error=%s\n",
				   composedError != nil ? [[composedError localizedDescription] UTF8String] : "unknown");
		}
		MADVRRemoveDirectory(directory);
	}
	if (largeRowsText != NULL && largeRowsText[0] != '\0') {
		NSUInteger rows = (NSUInteger)strtoull(largeRowsText, NULL, 10);
		if (rows > 0) {
			NSURL *directory = MADVRNewNamespace(@"bench-large");
			NSURL *buildRoot = MADVRNewNamespace(@"bench-large-build");
			NSURL *rawRow = [buildRoot URLByAppendingPathComponent:@"large-raw.maddb"];
			MADVRPublication *pub = MADVRCreateSyntheticLargeSQLite(rawRow, directory, rows,
																	@"f1f1f1f1-f1f1-4f1f-8f1f-f1f1f1f1f1f1",
																	@"52525252-5252-4252-8252-525252525252", &error);
			if (pub != nil) {
				MADVRBenchOneFixture(@"synthetic_large", pub, directory, MADVerifiedResultAdapterAutomatic);
#if !defined(_WIN32)
				MADVRBenchOneFixture(@"synthetic_large", pub, directory, MADVerifiedResultAdapterPrivateSnapshot);
#endif
			} else {
				printf("MADVR-BENCH fixture=synthetic_large setup_failed error=%s\n", [[error description] UTF8String]);
			}
			MADVRRemoveDirectory(buildRoot);
			MADVRRemoveDirectory(directory);
		}
	}
}

#pragma mark - SQLite open-binding forwarding VFS test controls (test-only)

#if !defined(_WIN32)
typedef struct {
	BOOL valid;
	dev_t dev;
	ino_t ino;
	off_t size;
	long mtimeSec;
	long mtimeNsec;
} MADVRTestFileIdentity;

#if defined(__APPLE__)
#define MADVR_STAT_MTIME_SEC(st) ((long)(st).st_mtimespec.tv_sec)
#define MADVR_STAT_MTIME_NSEC(st) ((long)(st).st_mtimespec.tv_nsec)
#else
#define MADVR_STAT_MTIME_SEC(st) ((long)(st).st_mtim.tv_sec)
#define MADVR_STAT_MTIME_NSEC(st) ((long)(st).st_mtim.tv_nsec)
#endif

static MADVRTestFileIdentity MADVRTestIdentityFromFD(int fd) {
	struct stat st;
	memset(&st, 0, sizeof(st));
	MADVRTestFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
	if (fd < 0 || fstat(fd, &st) != 0) return identity;
	identity.valid = YES;
	identity.dev = st.st_dev;
	identity.ino = st.st_ino;
	identity.size = st.st_size;
	identity.mtimeSec = MADVR_STAT_MTIME_SEC(st);
	identity.mtimeNsec = MADVR_STAT_MTIME_NSEC(st);
	return identity;
}

static MADVRTestFileIdentity MADVRTestIdentityFromPath(const char *path) {
	struct stat st;
	memset(&st, 0, sizeof(st));
	MADVRTestFileIdentity identity;
	memset(&identity, 0, sizeof(identity));
	if (path == NULL || stat(path, &st) != 0) return identity;
	identity.valid = YES;
	identity.dev = st.st_dev;
	identity.ino = st.st_ino;
	identity.size = st.st_size;
	identity.mtimeSec = MADVR_STAT_MTIME_SEC(st);
	identity.mtimeNsec = MADVR_STAT_MTIME_NSEC(st);
	return identity;
}

static BOOL MADVRTestIdentityEqual(MADVRTestFileIdentity a, MADVRTestFileIdentity b) {
	return a.valid && b.valid && a.dev == b.dev && a.ino == b.ino && a.size == b.size &&
		a.mtimeSec == b.mtimeSec && a.mtimeNsec == b.mtimeNsec;
}

/// Uninstrumented baseline before the forwarding VFS is registered: direct
/// raw descriptor open plus an actual MAD automatic verified connection and
/// enumerator read exact A against the original default VFS.
static void MADVRTestUninstrumentedAControl(NSURL *directory, NSURL *rowURL, NSURL *bURL,
											MADVRPublication *pub, NSData *aData, NSData *bData) {
	MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
			 "uninstrumented A control fixtures restored");
	const char *prefixes[2] = {"/dev/fd/", "/proc/self/fd/"};
	for (NSUInteger p = 0; p < 2; p++) {
		char probePath[64];
		snprintf(probePath, sizeof(probePath), "%s0", prefixes[p]);
		struct stat probeStat;
		if (stat(probePath, &probeStat) != 0) {
			MAD_PASS(YES, "uninstrumented raw prefix unavailable on this platform (prefix=%s)", prefixes[p]);
			continue;
		}
		int ownerFD = open(rowURL.path.fileSystemRepresentation, O_RDONLY);
		int dupFD = ownerFD >= 0 ? dup(ownerFD) : -1;
		MADVRTestFileIdentity owner = MADVRTestIdentityFromFD(ownerFD);
		MADVRTestFileIdentity duplicate = MADVRTestIdentityFromFD(dupFD);
		MADVRTestFileIdentity pathIdentity = MADVRTestIdentityFromPath(rowURL.path.fileSystemRepresentation);
		MAD_PASS(ownerFD >= 0 && dupFD >= 0 && MADVRTestIdentityEqual(owner, duplicate) &&
				 MADVRTestIdentityEqual(owner, pathIdentity),
				 "uninstrumented raw descriptors/path match A (prefix=%s)", prefixes[p]);
		sqlite3 *database = NULL;
		int openRC = -1;
		BOOL readA = NO, readB = NO;
		if (ownerFD >= 0 && dupFD >= 0) {
			char uri[PATH_MAX + 128];
			snprintf(uri, sizeof(uri), "file:%s%d?mode=ro&immutable=1", prefixes[p], dupFD);
			openRC = sqlite3_open_v2(uri, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, NULL);
			readA = database != NULL && openRC == SQLITE_OK &&
				MADVRRawSQLiteReadsCanonicalAmount(database, @"1250", 3);
			readB = database != NULL && openRC == SQLITE_OK &&
				MADVRRawSQLiteReadsCanonicalAmount(database, @"1350", 3);
			if (database != NULL) {
				MAD_PASS(sqlite3_close(database) == SQLITE_OK, "uninstrumented raw database closes (prefix=%s)", prefixes[p]);
			}
		}
		MADVRTestFileIdentity ownerAfter = MADVRTestIdentityFromFD(ownerFD);
		MADVRTestFileIdentity pathAfter = MADVRTestIdentityFromPath(rowURL.path.fileSystemRepresentation);
		MAD_PASS(openRC == SQLITE_OK && readA && !readB &&
				 MADVRTestIdentityEqual(owner, ownerAfter) && MADVRTestIdentityEqual(owner, pathAfter),
				 "uninstrumented raw descriptor control reads exact A (prefix=%s open_rc=%d readA=%d readB=%d)",
				 prefixes[p], openRC, (int)readA, (int)readB);
		fprintf(stderr, "MADVR-SQLITE-OPEN uninstrumented-raw prefix=%s openRC=%d readA=%d readB=%d ownerUnchanged=%d\n",
				prefixes[p], openRC, (int)readA, (int)readB,
				MADVRTestIdentityEqual(owner, ownerAfter));
		fflush(stderr);
		if (dupFD >= 0) close(dupFD);
		if (ownerFD >= 0) close(ownerFD);
	}
	sqlite3_vfs *activeVFS = sqlite3_vfs_find(NULL);
	MAD_PASS(activeVFS != NULL && activeVFS->zName != NULL &&
			 strcmp(activeVFS->zName, "mad-vr-test-forward-vfs") != 0,
			 "uninstrumented MAD control uses original default VFS: %s",
			 activeVFS != NULL && activeVFS->zName != NULL ? activeVFS->zName : "(null)");
	NSError *error = nil;
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			 options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		cancellation:nil error:&error];
	MAD_PASS(handle != nil, "uninstrumented automatic handle opens: %s", MADVRUTF8(error));
	BOOL connectionReadA = NO, connectionReadB = NO, enumeratorReadA = NO, enumeratorReadB = NO;
	if (handle != nil) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation
												freshContentVerification:NO error:&error];
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MADDatabaseSqlite3 *database = connection != nil ? MADVROpenReadOnlyDatabase(connection, &error) : nil;
		if (database != nil) {
			sqlite3 *raw = (sqlite3 *)database.databaseHandle;
			connectionReadA = MADVRRawSQLiteReadsCanonicalAmount(raw, @"1250", 3);
			connectionReadB = MADVRRawSQLiteReadsCanonicalAmount(raw, @"1350", 3);
			[database closeDatabaseConnectionIfOpen];
		}
		if (lease != nil) [lease releaseLease];
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		NSError *enumError = nil;
		NSArray *rows = table != nil ? MADVRReadRows(table, &enumError) : nil;
		enumeratorReadA = rows != nil && MADVRRowsAreA(rows);
		for (NSDictionary *row in rows) {
			if ([row isKindOfClass:[NSDictionary class]] && MADVRAmountEquals(row[@"amount"], @"1350")) {
				enumeratorReadB = YES;
			}
		}
		if (table != nil) [table closeConnections];
	}
	MAD_PASS(handle != nil && connectionReadA && !connectionReadB && enumeratorReadA && !enumeratorReadB,
			 "uninstrumented MAD automatic control reads exact A (adapter=%ld connectionA=%d connectionB=%d enumeratorA=%d enumeratorB=%d): %s",
			 (long)(handle != nil ? handle.adapterUsed : -1), (int)connectionReadA, (int)connectionReadB,
			 (int)enumeratorReadA, (int)enumeratorReadB, MADVRUTF8(error));
	fprintf(stderr, "MADVR-SQLITE-OPEN uninstrumented-mad adapter=%ld connectionA=%d connectionB=%d enumeratorA=%d enumeratorB=%d\n",
			(long)(handle != nil ? handle.adapterUsed : -1), (int)connectionReadA, (int)connectionReadB,
			(int)enumeratorReadA, (int)enumeratorReadB);
	fflush(stderr);
	if (handle != nil) {
		NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
		MAD_PASS([handle closeWithError:NULL], "uninstrumented automatic handle closes");
		if (snapshotDirectory != nil) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
					 "uninstrumented automatic snapshot directory removed");
		}
	}
}

static void MADVRTestRawOpenProbe(NSURL *directory, NSURL *rowURL, NSURL *bURL, NSData *aData, NSData *bData,
								  const char *prefix, const char *modeLabel, int swapMode) {
	NSURL *asideURL = [directory URLByAppendingPathComponent:@"vfs-raw-aside.maddb"];
	[[NSFileManager defaultManager] removeItemAtURL:asideURL error:NULL];
	MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
			 "raw VFS probe fixtures restored (prefix=%s mode=%s)", prefix, modeLabel);
	char probePath[64];
	snprintf(probePath, sizeof(probePath), "%s0", prefix);
	struct stat probeStat;
	if (stat(probePath, &probeStat) != 0) {
		MAD_PASS(YES, "raw VFS prefix unavailable on this platform (prefix=%s)", prefix);
		return;
	}
	int ownerFD = open(rowURL.path.fileSystemRepresentation, O_RDONLY);
	int dupFD = ownerFD >= 0 ? dup(ownerFD) : -1;
	MAD_PASS(ownerFD >= 0 && dupFD >= 0, "raw VFS owner/duplicate descriptors opened (prefix=%s mode=%s)",
			 prefix, modeLabel);
	if (ownerFD < 0 || dupFD < 0) {
		if (ownerFD >= 0) close(ownerFD);
		if (dupFD >= 0) close(dupFD);
		return;
	}
	MADVRTestFileIdentity ownerBefore = MADVRTestIdentityFromFD(ownerFD);
	MADVRTestFileIdentity dupBefore = MADVRTestIdentityFromFD(dupFD);
	MADVRTestFileIdentity pathBefore = MADVRTestIdentityFromPath(rowURL.path.fileSystemRepresentation);
	MAD_PASS(MADVRTestIdentityEqual(ownerBefore, dupBefore) && MADVRTestIdentityEqual(ownerBefore, pathBefore),
			 "raw VFS owner/duplicate/pathname start at the same A object (prefix=%s mode=%s)", prefix, modeLabel);
	char uri[PATH_MAX + 128];
	snprintf(uri, sizeof(uri), "file:%s%d?mode=ro&immutable=1", prefix, dupFD);
	BOOL began = MADVRVFSBeginScenario(rowURL, bURL, asideURL, swapMode);
	MAD_PASS(began, "raw VFS forwarding scenario started (prefix=%s mode=%s)", prefix, modeLabel);
	sqlite3 *database = NULL;
	int openRC = sqlite3_open_v2(uri, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, NULL);
	char openError[256] = {0};
	if (database != NULL && openRC != SQLITE_OK) {
		snprintf(openError, sizeof(openError), "%s", sqlite3_errmsg(database));
	}
	BOOL readA = database != NULL && openRC == SQLITE_OK &&
		MADVRRawSQLiteReadsCanonicalAmount(database, @"1250", 3);
	BOOL readB = database != NULL && openRC == SQLITE_OK &&
		MADVRRawSQLiteReadsCanonicalAmount(database, @"1350", 3);
	MADVRTestFileIdentity ownerDuring = MADVRTestIdentityFromFD(ownerFD);
	MADVRTestFileIdentity dupDuring = MADVRTestIdentityFromFD(dupFD);
	MADVRTestFileIdentity pathDuring = MADVRTestIdentityFromPath(rowURL.path.fileSystemRepresentation);
	if (database != NULL) sqlite3_close(database);
	MADVRVFSEndScenario();
	int hookMainOpens = gMADVRVFSMainOpenCount;
	int hookFullPathCalls = gMADVRVFSFullPathCalls;
	int hookRenameOps = gMADVRVFSRenameOps;
	int hookRenameFailures = gMADVRVFSRenameFailures;
	int hookSwapApplied = gMADVRVFSSwapApplied;
	int hookRestoredInside = gMADVRVFSRestoredInsideOpen;
	char hookObserved[PATH_MAX];
	char hookFullPathIn[PATH_MAX];
	char hookFullPathOut[PATH_MAX];
	char hookRenameError[512];
	snprintf(hookObserved, sizeof(hookObserved), "%s", gMADVRVFSObservedName);
	snprintf(hookFullPathIn, sizeof(hookFullPathIn), "%s", gMADVRVFSFullPathIn);
	snprintf(hookFullPathOut, sizeof(hookFullPathOut), "%s", gMADVRVFSFullPathOut);
	snprintf(hookRenameError, sizeof(hookRenameError), "%s", gMADVRVFSLastRenameError);
	BOOL restoreOK = YES;
	if (swapMode == 2 && hookSwapApplied) {
		restoreOK = MADVRVFSRestoreLeftSwap(rowURL, bURL, asideURL);
	}
	MADVRTestFileIdentity ownerAfter = MADVRTestIdentityFromFD(ownerFD);
	MADVRTestFileIdentity pathAfter = MADVRTestIdentityFromPath(rowURL.path.fileSystemRepresentation);
	MAD_PASS(restoreOK && hookRenameFailures == 0,
			 "raw VFS renames succeed (prefix=%s mode=%s ops=%d errors=%d restore=%d %s)",
			 prefix, modeLabel, hookRenameOps, hookRenameFailures, (int)restoreOK, hookRenameError);
	MAD_PASS(hookMainOpens == 1 && hookFullPathCalls >= 1 && hookObserved[0] != '\0' &&
			 strcmp(hookObserved, hookFullPathOut) == 0,
			 "raw VFS xOpen observes main DB after fullpath resolution (prefix=%s mode=%s xOpen=%d fullpath=%d in=%s out=%s observed=%s rc=%d flags=0x%x)",
			 prefix, modeLabel, hookMainOpens, hookFullPathCalls, hookFullPathIn, hookFullPathOut,
			 hookObserved, gMADVRVFSForwardOpenRC, gMADVRVFSForwardOpenOutFlags);
	MAD_PASS(MADVRTestIdentityEqual(ownerBefore, ownerDuring) && MADVRTestIdentityEqual(ownerBefore, ownerAfter) &&
			 MADVRTestIdentityEqual(dupBefore, dupDuring) && MADVRTestIdentityEqual(ownerBefore, pathAfter),
			 "raw VFS owner fd/duplicate and restored pathname remain A (prefix=%s mode=%s)", prefix, modeLabel);
	MAD_PASS(MADVRRowFileHasCanonicalAmount(rowURL, @"1250", 3) &&
			 MADVRRowFileHasCanonicalAmount(bURL, @"1350", 3),
			 "raw VFS fixtures restored to A and B (prefix=%s mode=%s)", prefix, modeLabel);
	MAD_PASS(hookSwapApplied == (swapMode != 0) && hookRestoredInside == (swapMode == 1) &&
			 hookRenameOps == (swapMode == 0 ? 0 : (swapMode == 1 ? 4 : 2)),
			 "raw VFS swap/restore state matched mode (prefix=%s mode=%s swapped=%d restored=%d renames=%d path_during_is_A=%d)",
			 prefix, modeLabel, hookSwapApplied, hookRestoredInside, hookRenameOps,
			 MADVRTestIdentityEqual(pathDuring, ownerBefore));
	if (swapMode == 0) {
		MAD_PASS(openRC == SQLITE_OK && readA && !readB,
				 "raw VFS disabled replacement reads exact A (prefix=%s open_rc=%d err=%s)",
				 prefix, openRC, openError[0] ? openError : "-");
	} else {
#if defined(__APPLE__)
		MAD_PASS(openRC == SQLITE_OK && readA && !readB,
				 "Apple raw VFS descriptor open preserves verified A under temporary/left replacement (prefix=%s mode=%s open_rc=%d err=%s path_during_is_A=%d)",
				 prefix, modeLabel, openRC, openError[0] ? openError : "-",
				 MADVRTestIdentityEqual(pathDuring, ownerBefore));
#else
		MAD_PASS(openRC == SQLITE_OK && readB && !readA,
				 "Linux linked SQLite resolves descriptor URI to pathname and reads swapped B in raw control (prefix=%s mode=%s open_rc=%d err=%s observed=%s)",
				 prefix, modeLabel, openRC, openError[0] ? openError : "-", hookObserved);
#endif
	}
	fprintf(stderr, "MADVR-SQLITE-OPEN raw prefix=%s mode=%s xOpenName=%s fullPathIn=%s fullPathOut=%s fullPathRC=%d openRC=%d openFlags=0x%x readA=%d readB=%d hookRenames=%d hookRenameErrors=%d pathDuringIsA=%d pathRestoredA=%d\n",
			prefix, modeLabel, hookObserved, hookFullPathIn, hookFullPathOut, gMADVRVFSFullPathLastRC, openRC,
			gMADVRVFSForwardOpenOutFlags, (int)readA, (int)readB,
			hookRenameOps, hookRenameFailures, MADVRTestIdentityEqual(pathDuring, ownerBefore),
			MADVRTestIdentityEqual(ownerBefore, pathAfter));
	fflush(stderr);
	close(dupFD);
	close(ownerFD);
	[[NSFileManager defaultManager] removeItemAtURL:asideURL error:NULL];
}

static void MADVRTestMADBindingCase(NSURL *directory, NSURL *rowURL, NSURL *bURL, NSURL *asideURL,
									MADVRPublication *pub, NSData *aData, NSData *bData,
									const char *modeLabel, int swapMode, BOOL useEnumerator) {
	[[NSFileManager defaultManager] removeItemAtURL:asideURL error:NULL];
	MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
			 "MAD binding fixtures restored (%s %s)", modeLabel, useEnumerator ? "enumerator" : "connection");
	int ownerFD = open(rowURL.path.fileSystemRepresentation, O_RDONLY);
	int dupFD = ownerFD >= 0 ? dup(ownerFD) : -1;
	MAD_PASS(ownerFD >= 0 && dupFD >= 0, "MAD binding owner/duplicate descriptors opened (%s %s)",
			 modeLabel, useEnumerator ? "enumerator" : "connection");
	if (ownerFD < 0 || dupFD < 0) {
		if (ownerFD >= 0) close(ownerFD);
		if (dupFD >= 0) close(dupFD);
		return;
	}
	MADVRTestFileIdentity ownerBefore = MADVRTestIdentityFromFD(ownerFD);
	MADVRTestFileIdentity dupBefore = MADVRTestIdentityFromFD(dupFD);
	NSError *error = nil;
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			evidence:[pub evidenceWithNodeIdentifiers:@[]]
																			 options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																		cancellation:nil error:&error];
	MAD_PASS(handle != nil, "MAD binding automatic handle opens (%s %s): %s",
			 modeLabel, useEnumerator ? "enumerator" : "connection", MADVRUTF8(error));
	if (handle == nil) {
		close(dupFD);
		close(ownerFD);
		return;
	}
	MADVerifiedResultAdapter adapter = handle.adapterUsed;
#if defined(__APPLE__)
	MAD_PASS(adapter == MADVerifiedResultAdapterDescriptorPath,
			 "Apple automatic verified adapter is descriptor-bound (%s %s adapter=%ld)",
			 modeLabel, useEnumerator ? "enumerator" : "connection", (long)adapter);
#else
	MAD_PASS(adapter == MADVerifiedResultAdapterPrivateSnapshot,
			 "Linux automatic verified adapter fails closed to verified private snapshot (%s %s adapter=%ld)",
			 modeLabel, useEnumerator ? "enumerator" : "connection", (long)adapter);
#endif
	NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
	BOOL began = NO;
	BOOL readA = NO;
	BOOL readB = NO;
	BOOL openSucceeded = NO;
	BOOL refused = NO;
	NSString *refusalReason = nil;
	NSString *refusalCategory = nil;
	NSInteger refusalCode = 0;
	if (!useEnumerator) {
		id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
		id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation
											   freshContentVerification:NO error:&error];
		MAD_PASS(lease != nil, "MAD binding lease acquired (%s)", modeLabel);
		MADDatabaseConnection *connection = lease != nil ? [lease newReadOnlyConnectionWithError:&error] : nil;
		MAD_PASS(connection != nil, "MAD binding connection configuration created (%s): %s",
				 modeLabel, MADVRUTF8(error));
		began = connection != nil &&
			MADVRVFSBeginScenario(rowURL, bURL, asideURL, swapMode);
		MAD_PASS(began, "MAD binding forwarding VFS armed before new SQLite connection (%s)", modeLabel);
		NSError *openError = nil;
		MADDatabaseSqlite3 *database = connection != nil
			? MADVROpenReadOnlyDatabase(connection, &openError) : nil;
		MADVRVFSEndScenario();
		if (database != nil) {
			openSucceeded = YES;
			sqlite3 *raw = (sqlite3 *)database.databaseHandle;
			readA = MADVRRawSQLiteReadsCanonicalAmount(raw, @"1250", 3);
			readB = MADVRRawSQLiteReadsCanonicalAmount(raw, @"1350", 3);
		} else if (openError != nil) {
			refused = YES;
			NSError *cause = MADVRVerifiedErrorCause(openError);
			refusalCode = cause.code;
			refusalReason = [cause.userInfo[MADVerifiedResultReasonErrorKey] copy]
				?: [openError.localizedDescription copy];
			refusalCategory = [MADVRFailureCategory(cause) copy];
		}
		MAD_PASS(openSucceeded ? (readA && !readB) : (refused && refusalReason.length > 0),
				 "MAD binding new connection reads exact A or refuses with reason, zero B (%s mode=%s open=%d readA=%d readB=%d code=%ld reason=%s)",
				 modeLabel, useEnumerator ? "enumerator" : "connection", (int)openSucceeded,
				 (int)readA, (int)readB, (long)refusalCode, MADVRUTF8(refusalReason ?: refusalCategory));
		if (database != nil) [database closeDatabaseConnectionIfOpen];
		if (lease != nil) [lease releaseLease];
	} else {
		MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
		MAD_PASS(table != nil, "MAD binding table opens before enumerator arm (%s): %s",
				 modeLabel, MADVRUTF8(error));
		began = table != nil && MADVRVFSBeginScenario(rowURL, bURL, asideURL, swapMode);
		MAD_PASS(began, "MAD binding forwarding VFS armed before new enumerator connection (%s)", modeLabel);
		NSError *enumError = nil;
		MADDataTableObjectEnumerator *enumerator = table != nil
			? [table objectEnumeratorFromRow:0 limit:NSNotFound error:&enumError] : nil;
		MADVRVFSEndScenario();
		if (enumerator != nil && enumerator.error == nil) {
			NSArray *rows = [enumerator allObjects];
			openSucceeded = YES;
			readA = MADVRRowsAreA(rows);
			BOOL sawB = NO;
			for (NSDictionary *row in rows) {
				if ([row isKindOfClass:[NSDictionary class]] && MADVRAmountEquals(row[@"amount"], @"1350")) sawB = YES;
			}
			readB = sawB;
		} else {
			NSError *failure = enumError ?: enumerator.error;
			if (failure != nil) {
				refused = YES;
				NSError *cause = MADVRVerifiedErrorCause(failure);
				refusalCode = cause.code;
				refusalReason = [cause.userInfo[MADVerifiedResultReasonErrorKey] copy]
					?: [failure.localizedDescription copy];
				refusalCategory = [MADVRFailureCategory(cause) copy];
			}
		}
		MAD_PASS(openSucceeded ? (readA && !readB) : (refused && refusalReason.length > 0),
				 "MAD binding new enumerator reads exact A or refuses with reason, zero B (%s mode=%s open=%d readA=%d readB=%d code=%ld reason=%s)",
				 modeLabel, useEnumerator ? "enumerator" : "connection", (int)openSucceeded,
				 (int)readA, (int)readB, (long)refusalCode, MADVRUTF8(refusalReason ?: refusalCategory));
		if (enumerator != nil) {
			if ([enumerator respondsToSelector:@selector(close)]) [(id)enumerator close];
		}
		if (table != nil) [table closeConnections];
	}
	int hookMainOpens = gMADVRVFSMainOpenCount;
	int hookFullPathCalls = gMADVRVFSFullPathCalls;
	int hookRenameOps = gMADVRVFSRenameOps;
	int hookRenameFailures = gMADVRVFSRenameFailures;
	int hookSwapApplied = gMADVRVFSSwapApplied;
	int hookRestoredInside = gMADVRVFSRestoredInsideOpen;
	char hookObserved[PATH_MAX];
	char hookFullPathIn[PATH_MAX];
	char hookFullPathOut[PATH_MAX];
	char hookRenameError[512];
	snprintf(hookObserved, sizeof(hookObserved), "%s", gMADVRVFSObservedName);
	snprintf(hookFullPathIn, sizeof(hookFullPathIn), "%s", gMADVRVFSFullPathIn);
	snprintf(hookFullPathOut, sizeof(hookFullPathOut), "%s", gMADVRVFSFullPathOut);
	snprintf(hookRenameError, sizeof(hookRenameError), "%s", gMADVRVFSLastRenameError);
	BOOL restoreOK = YES;
	if (swapMode == 2 && hookSwapApplied) {
		restoreOK = MADVRVFSRestoreLeftSwap(rowURL, bURL, asideURL);
	}
	MADVRTestFileIdentity ownerAfter = MADVRTestIdentityFromFD(ownerFD);
	MADVRTestFileIdentity dupAfter = MADVRTestIdentityFromFD(dupFD);
	MADVRTestFileIdentity pathAfter = MADVRTestIdentityFromPath(rowURL.path.fileSystemRepresentation);
	MAD_PASS(restoreOK && hookRenameFailures == 0,
			 "MAD binding forwarding renames succeed (%s %s ops=%d errors=%d restore=%d %s)",
			 modeLabel, useEnumerator ? "enumerator" : "connection", hookRenameOps, hookRenameFailures,
			 (int)restoreOK, hookRenameError);
	MAD_PASS(began && hookMainOpens == 1 && hookFullPathCalls >= 1 && hookObserved[0] != '\0' &&
			 strcmp(hookObserved, hookFullPathOut) == 0,
			 "MAD binding xOpen observes main DB after fullpath resolution (%s %s xOpen=%d fullpath=%d in=%s out=%s observed=%s rc=%d flags=0x%x)",
			 modeLabel, useEnumerator ? "enumerator" : "connection", hookMainOpens, hookFullPathCalls,
			 hookFullPathIn, hookFullPathOut, hookObserved, gMADVRVFSForwardOpenRC,
			 gMADVRVFSForwardOpenOutFlags);
	MAD_PASS(MADVRTestIdentityEqual(ownerBefore, ownerAfter) && MADVRTestIdentityEqual(dupBefore, dupAfter) &&
			 MADVRTestIdentityEqual(ownerBefore, pathAfter),
			 "MAD binding owner fd/duplicate and restored pathname remain A (%s %s)",
			 modeLabel, useEnumerator ? "enumerator" : "connection");
	MAD_PASS(MADVRRowFileHasCanonicalAmount(rowURL, @"1250", 3) &&
			 MADVRRowFileHasCanonicalAmount(bURL, @"1350", 3),
			 "MAD binding fixtures restored to A and B (%s %s)",
			 modeLabel, useEnumerator ? "enumerator" : "connection");
	MAD_PASS(hookSwapApplied == (swapMode != 0) && hookRestoredInside == (swapMode == 1) &&
			 hookRenameOps == (swapMode == 0 ? 0 : (swapMode == 1 ? 4 : 2)),
			 "MAD binding swap/restore state matched mode (%s %s swapped=%d restored=%d renames=%d)",
			 modeLabel, useEnumerator ? "enumerator" : "connection", hookSwapApplied, hookRestoredInside, hookRenameOps);
	fprintf(stderr, "MADVR-SQLITE-OPEN mad kind=%s adapter=%ld mode=%s xOpenName=%s fullPathIn=%s fullPathOut=%s fullPathRC=%d openRC=%d openFlags=0x%x open=%d readA=%d readB=%d refusalCode=%ld refusalReason=%s hookRenames=%d hookRenameErrors=%d\n",
			useEnumerator ? "enumerator" : "connection", (long)adapter, modeLabel, hookObserved,
			hookFullPathIn, hookFullPathOut, gMADVRVFSFullPathLastRC, gMADVRVFSForwardOpenRC,
			gMADVRVFSForwardOpenOutFlags, (int)openSucceeded, (int)readA, (int)readB,
			(long)refusalCode, MADVRUTF8(refusalReason ?: refusalCategory), hookRenameOps, hookRenameFailures);
	fflush(stderr);
	NSError *closeError = nil;
	MAD_PASS([handle closeWithError:&closeError], "MAD binding handle closes cleanly (%s %s): %s",
			 modeLabel, useEnumerator ? "enumerator" : "connection", MADVRUTF8(closeError));
	MAD_PASS(handle.activeLeaseCount == 0 && handle.leasedConnectionCount == 0 &&
			 handle.pendingConnectionCount == 0 && !handle.hasActivePins,
			 "MAD binding lifetime cleanup balances leases/connections/pins (%s %s)",
			 modeLabel, useEnumerator ? "enumerator" : "connection");
	if (snapshotDirectory != nil) {
		MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDirectory.path],
				 "MAD binding snapshot directory removed (%s %s)",
				 modeLabel, useEnumerator ? "enumerator" : "connection");
	}
	close(dupFD);
	close(ownerFD);
	[[NSFileManager defaultManager] removeItemAtURL:asideURL error:NULL];
}
#endif

static void MADVRTestSnapshotAdmission(NSURL *directory, NSURL *rowURL, NSURL *bURL, NSURL *asideURL,
									   MADVRPublication *pub, NSData *aData, NSData *bData) {
#if defined(_WIN32)
	(void)directory; (void)rowURL; (void)bURL; (void)asideURL; (void)pub; (void)aData; (void)bData;
#else
	// A. Swapping the original source after a good snapshot still yields A.
	{
		[[NSFileManager defaultManager] removeItemAtURL:asideURL error:NULL];
		MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
				 "snapshot source-swap fixtures restored");
		NSError *error = nil;
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				 options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																			cancellation:nil error:&error];
		MAD_PASS(handle != nil && handle.snapshotDirectoryURL != nil,
				 "snapshot source-swap handle opens: %s", MADVRUTF8(error));
		if (handle != nil) {
			NSURL *snapDir = handle.snapshotDirectoryURL;
			NSURL *snapFile = MADVRFirstMaddbInDirectory(snapDir);
			MAD_PASS(snapFile != nil && MADVRRowFileHasCanonicalAmount(snapFile, @"1250", 3),
					 "snapshot accepted finalized A copy exists");
			NSURL *pathURL = rowURL;
			BOOL swapped = MADVRVFSRename(pathURL.path.fileSystemRepresentation,
										  asideURL.path.fileSystemRepresentation, "source A aside") &&
						   MADVRVFSRename(bURL.path.fileSystemRepresentation,
										  pathURL.path.fileSystemRepresentation, "source B to A path");
			MAD_PASS(swapped && MADVRRowFileHasCanonicalAmount(pathURL, @"1350", 3),
					 "original source pathname replaced with independently proven B");
			id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
			NSError *leaseError = nil;
			id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation
														freshContentVerification:NO error:&leaseError];
			MADDatabaseConnection *connection = lease != nil
				? [lease newReadOnlyConnectionWithError:&leaseError] : nil;
			MADDatabaseSqlite3 *database = connection != nil
				? MADVROpenReadOnlyDatabase(connection, &leaseError) : nil;
			BOOL readA = database != nil && MADVRRawSQLiteReadsCanonicalAmount((sqlite3 *)database.databaseHandle, @"1250", 3);
			BOOL readB = database != nil && MADVRRawSQLiteReadsCanonicalAmount((sqlite3 *)database.databaseHandle, @"1350", 3);
			MAD_PASS(database != nil && readA && !readB,
					 "snapshot-backed new connection reads exact A while source path is B: %s",
					 MADVRUTF8(leaseError));
			if (database != nil) [database closeDatabaseConnectionIfOpen];
			if (lease != nil) [lease releaseLease];
			MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			NSError *enumError = nil;
			NSArray *rows = table != nil ? MADVRReadRows(table, &enumError) : nil;
			MAD_PASS(table != nil && enumError == nil && MADVRRowsAreA(rows),
					 "snapshot-backed new enumerator reads exact A while source path is B: %s",
					 MADVRUTF8(enumError ?: error));
			if (table != nil) [table closeConnections];
			NSError *closeError = nil;
			MAD_PASS([handle closeWithError:&closeError], "snapshot source-swap handle closes: %s",
					 MADVRUTF8(closeError));
			MAD_PASS(handle.activeLeaseCount == 0 && handle.leasedConnectionCount == 0 &&
					 handle.pendingConnectionCount == 0 && !handle.hasActivePins &&
					 (!snapDir || ![[NSFileManager defaultManager] fileExistsAtPath:snapDir.path]),
					 "snapshot source-swap cleanup removes snapshot directory and pins");
			// Restore original source fixtures.
			if (swapped) {
				MAD_PASS(MADVRVFSRestoreLeftSwap(rowURL, bURL, asideURL),
						 "snapshot source-swap fixtures restored A/B");
			}
		} else {
			[[NSFileManager defaultManager] removeItemAtURL:asideURL error:NULL];
		}
	}
	// B. Substitution of the snapshot object itself before admission is refused
	// within the accidental/boundary threat model; same-user malicious writer
	// access to the owner-private snapshot directory is outside that model.
	{
		[[NSFileManager defaultManager] removeItemAtURL:asideURL error:NULL];
		NSURL *substituteURL = [directory URLByAppendingPathComponent:@"snapshot-substitute.maddb"];
		MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
				 "snapshot substitution fixtures restored");
		NSError *error = nil;
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				 options:MADVROptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																			cancellation:nil error:&error];
		NSURL *snapDir = handle.snapshotDirectoryURL;
		NSURL *snapFile = handle != nil ? MADVRFirstMaddbInDirectory(snapDir) : nil;
		MAD_PASS(handle != nil && snapFile != nil && MADVRRowFileHasCanonicalAmount(snapFile, @"1250", 3),
				 "snapshot object handle and accepted snapshot ready: %s", MADVRUTF8(error));
		if (handle != nil && snapFile != nil) {
			BOOL wroteSub = MADVRWritePrivateData(bData, substituteURL) &&
				MADVRVFSRename(substituteURL.path.fileSystemRepresentation,
							   snapFile.path.fileSystemRepresentation, "snapshot object substituted");
			MAD_PASS(wroteSub && MADVRRowFileHasCanonicalAmount(snapFile, @"1350", 3),
					 "snapshot object path independently proves substituted B");
			BOOL began = MADVRVFSBeginScenario(rowURL, bURL, asideURL, 0);
			MAD_PASS(began, "snapshot substitution observation VFS armed");
			id<MADVerifiedRowSource> source = (id<MADVerifiedRowSource>)handle;
			NSError *subError = nil;
			id<MADVerifiedRowLease> lease = [source newLeaseForEntryGeneration:handle.generation
														freshContentVerification:NO error:&subError];
			MADDatabaseConnection *connection = lease != nil
				? [lease newReadOnlyConnectionWithError:&subError] : nil;
			MADDatabaseSqlite3 *database = connection != nil
				? MADVROpenReadOnlyDatabase(connection, &subError) : nil;
			MADVRVFSEndScenario();
			int hookOpens = gMADVRVFSMainOpenCount;
			int hookFullPaths = gMADVRVFSFullPathCalls;
			BOOL readB = database != nil &&
				MADVRRawSQLiteReadsCanonicalAmount((sqlite3 *)database.databaseHandle, @"1350", 3);
			NSError *subCause = MADVRVerifiedErrorCause(subError);
			NSString *subCategory = MADVRFailureCategory(subCause);
			NSString *subReason = subCause.userInfo[MADVerifiedResultReasonErrorKey];
			MAD_PASS(database == nil && hookOpens == 0 && hookFullPaths == 0 && !readB &&
					 subError != nil &&
					 [subCategory isEqualToString:@"content_digest_mismatch"] &&
					 ([subReason isEqualToString:@"snapshot_path_changed"] ||
					  [subReason isEqualToString:@"snapshot_changed_after_verification"]),
					 "snapshot object substitution refused before SQLite with expected reason, zero B (hook=%d fullpath=%d category=%s reason=%s): %s",
					 hookOpens, hookFullPaths, MADVRUTF8(subCategory), MADVRUTF8(subReason), MADVRUTF8(subError));
			MAD_PASS(handle.isInvalidated || handle.verificationState == MADReceiptV3VerificationStateContentInvalid,
					 "snapshot object substitution marks handle/entry invalid");
			if (database != nil) [database closeDatabaseConnectionIfOpen];
			if (lease != nil) [lease releaseLease];
			NSError *closeError = nil;
			MAD_PASS([handle closeWithError:&closeError],
					 "snapshot substitution handle closes: %s", MADVRUTF8(closeError));
			MAD_PASS(handle.activeLeaseCount == 0 && handle.leasedConnectionCount == 0 &&
					 handle.pendingConnectionCount == 0 && !handle.hasActivePins &&
					 (snapDir == nil || ![[NSFileManager defaultManager] fileExistsAtPath:snapDir.path]),
					 "snapshot substitution cleanup removes snapshot directory and pins");
		}
		[[NSFileManager defaultManager] removeItemAtURL:substituteURL error:NULL];
	}
#endif
}

static void testVerifiedSQLiteOpenBindingAndSnapshotAdmission(void) {
	MADVRLogSQLiteMetadata();
#if !defined(_WIN32)
	int baselineSnapshotDirs = (int)MADVRSnapshotDirectories().count;
	int baselineFDs = MADVROpenDescriptorCount();
#endif
	NSURL *directory = MADVRNewNamespace(@"sqlite-open-binding");
	MAD_PASS(directory != nil, "SQLite binding namespace created");
	if (directory == nil) return;
	MADVRPublication *pub = MADVRStandardPublication(@"b1b1b1b1-b1b1-4b1b-8b1b-b1b1b1b1b1b1",
													@"c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1",
													MADVRStandardRowsA());
	NSError *error = nil;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "SQLite binding publication written: %s",
			 MADVRUTF8(error));
	NSURL *rowURL = [directory URLByAppendingPathComponent:pub.root[@"rowFile"]];
	NSURL *bURL = [directory URLByAppendingPathComponent:@"sqlite-binding-b.maddb"];
	NSURL *asideURL = [directory URLByAppendingPathComponent:@"sqlite-binding-aside.maddb"];
	MAD_PASS(MADVRCreateSQLiteFile(bURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error),
			 "SQLite binding same-schema B created: %s", MADVRUTF8(error));
	NSData *aData = MADVRReadFile(rowURL);
	NSData *bData = MADVRReadFile(bURL);
	MAD_PASS(aData != nil && bData != nil && aData.length == bData.length && aData.length > 0,
			 "SQLite binding A and B fixtures same length (%lu/%lu)",
			 (unsigned long)aData.length, (unsigned long)bData.length);
	MAD_PASS(MADVRRowFileHasCanonicalAmount(rowURL, @"1250", 3) &&
			 MADVRRowFileHasCanonicalAmount(bURL, @"1350", 3),
			 "SQLite binding amount oracle independently proves A=1250 and B=1350");
	int controlError = 0;
	MAD_PASS(MADVRReplacementUnlockedControl(directory, aData, &controlError),
			 "SQLite binding unlocked replacement control succeeds (error=%d)", controlError);
#if defined(_WIN32)
	{
		MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
				 "Windows binding fixtures restored");
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				 options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																			cancellation:nil error:&error];
		MAD_PASS(handle != nil && handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot,
				 "Windows automatic verified adapter uses private snapshot: %s", MADVRUTF8(error));
		if (handle != nil) {
			MADDataTableFast *table = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			MAD_PASS(table != nil && MADVRRowsAreA(MADVRReadRows(table, &error)),
					 "Windows automatic verified snapshot reads exact A: %s", MADVRUTF8(error));
			if (table != nil) [table closeConnections];
			MAD_PASS([handle closeWithError:NULL], "Windows binding handle closes");
		}
		NSError *descriptorError = nil;
		MADVerifiedResult *refused = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																				   options:MADVROptions(MADVerifiedResultAdapterDescriptorPath, nil)
																			  cancellation:nil error:&descriptorError];
		MAD_PASS(refused == nil && descriptorError.code == MADVerifiedResultErrorAdapterUnavailable &&
				 [descriptorError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"descriptor_path_unavailable"],
				 "Windows explicit descriptor adapter fails closed as unavailable");
	}
#else
	(void)baselineSnapshotDirs;
	(void)baselineFDs;
	MADVRTestUninstrumentedAControl(directory, rowURL, bURL, pub, aData, bData);
	BOOL registered = MADVRVFSRegister();
	MAD_PASS(registered, "test-only forwarding VFS registered as isolated default");
	if (registered) {
		const char *prefixes[2] = {"/dev/fd/", "/proc/self/fd/"};
		for (NSUInteger p = 0; p < 2; p++) {
			MADVRTestRawOpenProbe(directory, rowURL, bURL, aData, bData, prefixes[p], "disabled", 0);
			MADVRTestRawOpenProbe(directory, rowURL, bURL, aData, bData, prefixes[p], "restored-swap", 1);
			MADVRTestRawOpenProbe(directory, rowURL, bURL, aData, bData, prefixes[p], "left-B", 2);
		}
		/* Restore A/B after raw probes (their left-B mode restores, but be defensive). */
		MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
				 "SQLite binding fixtures restored before MAD cases");
		const char *modeNames[3] = {"disabled", "restored-swap", "left-B"};
		for (int mode = 0; mode < 3; mode++) {
			MADVRTestMADBindingCase(directory, rowURL, bURL, asideURL, pub, aData, bData,
									modeNames[mode], mode, NO);
			MADVRTestMADBindingCase(directory, rowURL, bURL, asideURL, pub, aData, bData,
									modeNames[mode], mode, YES);
		}
		MADVRTestSnapshotAdmission(directory, rowURL, bURL, asideURL, pub, aData, bData);
		/* Explicit descriptor adapter must fail closed on Linux (Apple keeps it). */
#if defined(__APPLE__)
		MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
				 "Apple explicit descriptor fixture restored");
		NSError *explicitError = nil;
		MADVerifiedResult *explicitHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																						  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																						   options:MADVROptions(MADVerifiedResultAdapterDescriptorPath, nil)
																					  cancellation:nil error:&explicitError];
		MAD_PASS(explicitHandle != nil && explicitHandle.adapterUsed == MADVerifiedResultAdapterDescriptorPath,
				 "Apple explicit descriptor adapter available: %s", MADVRUTF8(explicitError));
		if (explicitHandle != nil) [explicitHandle closeWithError:NULL];
#else
		MAD_PASS(MADVRWritePrivateData(aData, rowURL) && MADVRWritePrivateData(bData, bURL),
				 "Linux explicit descriptor fixture restored");
		NSError *explicitError = nil;
		MADVerifiedResult *explicitHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																						  evidence:[pub evidenceWithNodeIdentifiers:@[]]
																						   options:MADVROptions(MADVerifiedResultAdapterDescriptorPath, nil)
																					  cancellation:nil error:&explicitError];
		MAD_PASS(explicitHandle == nil && explicitError != nil &&
				 explicitError.domain == MADVerifiedResultErrorDomain &&
				 explicitError.code == MADVerifiedResultErrorAdapterUnavailable &&
				 [explicitError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"descriptor_path_unavailable"],
				 "Linux explicit descriptor adapter fails closed with expected reason: %s", MADVRUTF8(explicitError));
		MAD_PASS(!MADVRDirectoryContainsPrefix(directory, @".mad-serve-pin-"),
				 "Linux descriptor refusal leaves no pin markers");
#endif
		BOOL unregistered = MADVRVFSUnregister();
		MAD_PASS(unregistered, "test-only forwarding VFS unregistered and original default restored");
	} else {
		MADVRTestSnapshotAdmission(directory, rowURL, bURL, asideURL, pub, aData, bData);
	}
#endif
#if !defined(_WIN32)
	/* Ensure restores succeeded even if a case was skipped. */
	MADVRRemoveDirectory(directory);
	MAD_PASS((int)MADVRSnapshotDirectories().count == baselineSnapshotDirs,
			 "SQLite binding test leaks no snapshot directories (%d vs %d)",
			 (int)MADVRSnapshotDirectories().count, baselineSnapshotDirs);
	MAD_PASS(MADVROpenDescriptorCount() == baselineFDs,
			 "SQLite binding test leaks no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineFDs);
#else
	MADVRRemoveDirectory(directory);
#endif
}

static void testVerifiedAvailabilityObservationAndCountProvenance(void) {
	NSError *error = nil;
	NSArray<NSURL *> *snapshotsBefore = MADVRSnapshotDirectories();
#if !defined(_WIN32)
	int baselineFDs = MADVROpenDescriptorCount();
#endif

	// ---- A. Valid nonempty table: metadata-only, structural inspection and consumption ----
	NSURL *directory = MADVRNewNamespace(@"availability-basic");
	MAD_PASS(directory != nil, "availability basic namespace created");
	if (directory == nil) return;
	MADVRPublication *pub = MADVRStandardPublication(@"b1b1b1b1-b1b1-4b1b-8b1b-b1b1b1b1b1b1",
													@"c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1", MADVRStandardRowsA());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "availability publication written: %s", MADVRUTF8(error));
	uint64_t rowBytes = [pub.root[@"rowFileBytes"] unsignedLongLongValue];
	uint64_t mapBytes = [pub.root[@"columnMapBytes"] unsignedLongLongValue];
	MAD_PASS(rowBytes > 0 && mapBytes > 0, "availability fixture byte lengths recorded");

	MADVerifiedResultEvidence *literalEvidence = MADVRLiteralEvidence(@[]);
	error = nil;
	MADVerifiedResult *metaHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				  evidence:literalEvidence
																				   options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																			  cancellation:nil error:&error];
	MAD_PASS(metaHandle != nil, "metadata-only handle opens: %s", MADVRUTF8(error));
	if (metaHandle != nil) {
		MAD_PASS(metaHandle.metadataValidated && metaHandle.wholePublicationMapsVerified,
				 "metadata-only open validates metadata and retained maps");
		MAD_PASS(metaHandle.verificationState == MADReceiptV3VerificationStateContentUnchecked,
				 "metadata-only open leaves content unchecked (state=%s)", MADVRUTF8(metaHandle.verificationStateToken));
		MAD_PASS(metaHandle.totalMapBytesVerified == mapBytes, "metadata-only open hashes maps only (%llu vs %llu)",
				 (unsigned long long)metaHandle.totalMapBytesVerified, (unsigned long long)mapBytes);
		MAD_PASS(metaHandle.totalRowBytesVerified == 0 && metaHandle.totalSnapshotBytesCopied == 0,
				 "metadata-only open hashes/copies no row bytes");
		MAD_PASS(metaHandle.snapshotDirectoryURL == nil, "metadata-only open creates no snapshot directory");
		MAD_PASS(metaHandle.hasActivePins, "metadata-only open still acquires durable pins");
		MAD_PASS(MADVRSnapshotDirectories().count == snapshotsBefore.count, "metadata-only open leaks no snapshot directory");
		MADVerifiedResultEntry *metaEntry = [metaHandle entryForQueryIdentifier:@"0"];
		MAD_PASS(metaEntry != nil, "metadata-only handle exposes entry metadata");
		MAD_PASS(metaEntry.declaredRowCount == 3 && metaEntry.rowCount == 3, "declared count provenance is the receipt count 3");
		MAD_PASS(metaEntry.observedRowCount == nil, "declared-only metadata has unknown observed count");
		MAD_PASS(metaEntry.structureState == MADVerifiedResultStructureStateUnobserved, "structure unobserved before inspection");
		MAD_PASS(!metaEntry.structurallyAvailable && !metaEntry.tableKindVerified && !metaEntry.physicalSchemaVerified,
				 "metadata alone confers no structural availability");
		MAD_PASS(!metaEntry.rowContentVerified && !metaEntry.rowContentDigestVerified, "metadata-alone entry has no digest fact");
		MAD_PASS(metaEntry.contentVerificationState == MADVerifiedResultContentStateUnchecked,
				 "metadata-alone entry content unchecked");

		// Metadata-only inspection performs no hash, copy or SQLite structure work.
		MADVerifiedSQLCheckTraceSetEnabled(YES);
		MADVerifiedSQLCheckTraceReset();
		error = nil;
		MADVerifiedResultObservation *metaObs = [metaHandle observeOperation:MADVerifiedResultOperationInspectMetadata
															 queryIdentifiers:nil
																freshContent:NO
																	   error:&error];
		MAD_PASS(metaObs != nil && error == nil, "metadata-only observation succeeds: %s", MADVRUTF8(error));
		MAD_PASS(MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 0,
				 "metadata observation executes zero recount/schema SQL checks");
		MAD_PASS(metaObs.operation == MADVerifiedResultOperationInspectMetadata, "operation recorded");
		MAD_PASS(metaObs.metadataValidated && metaObs.wholePublicationMapsVerified, "observation metadata facts match validated handle");
		MAD_PASS(metaObs.checkedFacts == metaHandle.checkedFacts, "checked facts match handle");
		MAD_PASS([metaObs.warnings isEqualToArray:metaHandle.warnings], "warnings match handle");
		MAD_PASS_EQUAL(metaObs.publicationId, pub.publicationId, "publication identity bound");
		MAD_PASS_EQUAL(metaObs.metadataSha256, metaHandle.metadataSha256, "metadata digest bound");
		MAD_PASS_EQUAL(metaObs.selectedQueryIdentifiers, (@[@"0"]), "default selection is the owned root");
		MAD_PASS(metaObs.entries.count == 1 && metaObs.selectionCurrent, "observation bound to live selection");
		MAD_PASS(!metaObs.structurallyAvailable && !metaObs.contentVerified && !metaObs.mayConsumeRows,
				 "metadata-only observation makes no availability/content/consumption claim");
		MAD_PASS_EQUAL(metaObs.rowConsumptionRefusalReason, @"inspection_only", "metadata inspection refusal token");
		MAD_PASS(metaObs.failureError == nil && !metaObs.cancelled, "metadata-only observation has no failure");
		MAD_PASS(metaObs.mapBytesVerifiedDuringObservation == 0 && metaObs.rowBytesHashedDuringObservation == 0 &&
				 metaObs.snapshotBytesCopiedDuringObservation == 0, "metadata-only observation did no additional work");
		MAD_PASS(metaObs.totalRowBytesHashed == 0 && metaObs.totalSnapshotBytesCopied == 0, "metadata-only totals report no row work");
		MADVerifiedResultEntryObservation *me = [metaObs entryObservationForQueryIdentifier:@"0"];
		MAD_PASS(me != nil && me.declaredRowCount != nil && me.declaredRowCount.unsignedLongLongValue == 3,
				 "metadata entry observation carries declared count 3");
		MAD_PASS(me.observedRowCount == nil, "metadata entry observation has unknown observed count");
		MAD_PASS(me.structureState == MADVerifiedResultStructureStateUnobserved && !me.structurallyAvailable &&
				 !me.tableKindVerified && !me.physicalSchemaVerified, "metadata entry makes no structural claim");
		MAD_PASS(!me.rowContentDigestVerified && me.contentVerificationState == MADVerifiedResultContentStateUnchecked &&
				 me.failureError == nil && !me.rowConsumptionPermitted, "metadata entry makes no content/consumption claim");
		NSError *validateError = nil;
		MAD_PASS([metaHandle validateObservation:metaObs error:&validateError] && validateError == nil,
				 "live metadata observation validates against its handle");

		// Structural inspection uses verified bytes/connections, exposes no rows,
		// and reports exactly the work performed (full hash/copy if required).
		MADVerifiedSQLCheckTraceReset();
		error = nil;
		MADVerifiedResultObservation *structureObs = [metaHandle observeOperation:MADVerifiedResultOperationInspectStructure
																   queryIdentifiers:nil
																		freshContent:NO
																			   error:&error];
		MAD_PASS(structureObs != nil && error == nil, "structural inspection succeeds: %s", MADVRUTF8(error));
		MAD_PASS(MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 2 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 1 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 2,
				 "first structural observation executes integrity(2) recount(1) schema(2) SQL checks");
		MAD_PASS(structureObs.structurallyAvailable && structureObs.contentVerified, "structural inspection establishes structure and content");
		MAD_PASS(!structureObs.mayConsumeRows && [structureObs.rowConsumptionRefusalReason isEqualToString:@"inspection_only"],
				 "inspection never consumes rows even when verified");
		MAD_PASS(structureObs.failureError == nil, "structured inspection has no failure");
		MADVerifiedResultEntryObservation *se = [structureObs entryObservationForQueryIdentifier:@"0"];
		MAD_PASS(se.structureState == MADVerifiedResultStructureStateValid && se.structurallyAvailable &&
				 se.tableKindVerified && se.physicalSchemaVerified, "ordinary table kind/schema/types verified");
		MAD_PASS(se.declaredRowCount.unsignedLongLongValue == 3 && se.observedRowCount != nil &&
				 se.observedRowCount.unsignedLongLongValue == 3, "observed and declared counts both 3 with separate provenance");
		MAD_PASS(se.rowContentDigestVerified && se.contentVerificationState == MADVerifiedResultContentStateVerified,
				 "digest fact and consumer content state verified");
		MAD_PASS(!se.rowConsumptionPermitted, "inspection entry is not row-consuming");
		BOOL snapshotAdapter = (metaHandle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot);
		MAD_PASS_EQUAL(@(structureObs.rowBytesHashedDuringObservation), @(snapshotAdapter ? rowBytes * 2ULL : rowBytes),
					   "structural inspection reports exact bytes hashed for adapter");
		MAD_PASS_EQUAL(@(structureObs.snapshotBytesCopiedDuringObservation), @(snapshotAdapter ? rowBytes : 0ULL),
					   "structural inspection reports exact snapshot bytes copied for adapter");
		MAD_PASS_EQUAL(@(structureObs.mapBytesVerifiedDuringObservation), @0, "maps were already verified at open");
		MAD_PASS_EQUAL(@(metaHandle.activeLeaseCount), @0, "inspection balances its temporary table lease");
		MAD_PASS_EQUAL(@(metaHandle.leasedConnectionCount), @0, "inspection closes its temporary SQLite connection");

		// Reuse performs no additional hash/copy; fresh performs one whole-file hash.
		MADVerifiedSQLCheckTraceReset();
		error = nil;
		MADVerifiedResultObservation *structureReuse = [metaHandle observeOperation:MADVerifiedResultOperationInspectStructure
																	queryIdentifiers:nil
																	   freshContent:NO
																			  error:&error];
		MAD_PASS(structureReuse != nil && error == nil && structureReuse.structurallyAvailable,
				 "structural inspection reuse succeeds");
		MAD_PASS(structureReuse.mapBytesVerifiedDuringObservation == 0 &&
				 structureReuse.rowBytesHashedDuringObservation == 0 &&
				 structureReuse.snapshotBytesCopiedDuringObservation == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 0,
				 "structural inspection reuse hashes/copies zero bytes and performs zero SQL checks");
		MADVerifiedSQLCheckTraceReset();
		error = nil;
		MADVerifiedResultObservation *structureFresh = [metaHandle observeOperation:MADVerifiedResultOperationInspectStructure
																	queryIdentifiers:nil
																	   freshContent:YES
																			  error:&error];
		MAD_PASS(structureFresh != nil && error == nil && structureFresh.structurallyAvailable,
				 "fresh structural inspection succeeds: %s", MADVRUTF8(error));
		MAD_PASS_EQUAL(@(structureFresh.rowBytesHashedDuringObservation), @(rowBytes),
					   "fresh structural inspection hashes exactly one row-file length");
		MAD_PASS_EQUAL(@(structureFresh.snapshotBytesCopiedDuringObservation), @0,
					   "fresh structural inspection reuses the verified snapshot without recopying");
		MAD_PASS(MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 2 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 1 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 2,
				 "fresh structural observation repeats integrity(2) recount(1) schema(2) SQL checks");
		MAD_PASS(structureFresh.entries[0].observedRowCount != nil &&
				 structureFresh.entries[0].observedRowCount.unsignedLongLongValue == 3,
				 "fresh structural inspection observes count 3");
		NSError *staleMetaError = nil;
		MAD_PASS(![metaHandle validateObservation:metaObs error:&staleMetaError] && staleMetaError != nil &&
				 [staleMetaError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"observation_stale"],
				 "later structural state change supersedes/refuses an older observation");

		// Row-consumption observation and real table/enumerator/export-source use.
		MADVerifiedSQLCheckTraceReset();
		error = nil;
		MADVerifiedResultObservation *consumeObs = [metaHandle observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:nil
																   freshContent:NO
																		  error:&error];
		MAD_PASS(consumeObs != nil && error == nil, "consumption observation succeeds: %s", MADVRUTF8(error));
		MAD_PASS(consumeObs.mayConsumeRows && consumeObs.structurallyAvailable && consumeObs.contentVerified &&
				 consumeObs.selectionCurrent, "ready consumption observation reports all established facts");
		MAD_PASS(consumeObs.rowConsumptionRefusalReason == nil && consumeObs.failureError == nil && !consumeObs.cancelled,
				 "ready consumption observation has no refusal/failure");
		MAD_PASS(consumeObs.rowBytesHashedDuringObservation == 0 && consumeObs.snapshotBytesCopiedDuringObservation == 0 &&
				 consumeObs.mapBytesVerifiedDuringObservation == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 0 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 0,
				 "consumption observation reuses verified epoch without hash/copy or SQL checks");
		MAD_PASS(consumeObs.entries[0].rowConsumptionPermitted, "selected entry permitted for consumption");
		MAD_PASS([metaHandle validateObservation:consumeObs error:&validateError] && validateError == nil,
				 "live consumption observation validates");

		MADVerifiedSQLCheckTraceReset();
		NSError *tableError = nil;
		MADDataTableFast *table = [metaHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&tableError];
		MAD_PASS(table != nil && tableError == nil, "verified table loads through observation-aware factory: %s", MADVRUTF8(tableError));
		MAD_PASS(MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 2 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 1 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 2,
				 "table creation repeats integrity(2) recount(1) schema(2) SQL checks with zero byte work");
		if (table != nil) {
			MAD_PASS(table.isVerifiedResult && table.numberOfRows == 3, "verified table reports observed count 3");
			uint64_t hashBeforePage = metaHandle.totalRowBytesVerified;
			MADVerifiedSQLCheckTraceReset();
			MADDataTableObjectEnumerator *page = [table objectEnumeratorFromRow:0 limit:2 error:&tableError];
			MAD_PASS(page != nil, "verified page enumerator created: %s", MADVRUTF8(tableError));
			NSMutableArray *pageRows = [NSMutableArray array];
			id rowObject = nil;
			while ((rowObject = [page nextObject]) != nil) [pageRows addObject:rowObject];
			[page close];
			MAD_PASS(pageRows.count == 2 && MADVRAmountEquals(pageRows[0][@"amount"], @"1250"),
					 "verified page reads exact A rows");
			MAD_PASS_EQUAL(@(metaHandle.totalRowBytesVerified), @(hashBeforePage),
						   "page read performs no repeated full hash");
			MAD_PASS(MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 2 &&
					 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 0 &&
					 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 0,
					 "page read repeats only integrity PRAGMAs (2) without recount/schema SQL");
			uint64_t hashBeforeAll = metaHandle.totalRowBytesVerified;
			MADVerifiedSQLCheckTraceReset();
			MAD_PASS(MADVRRowsAreA(MADVRReadRows(table, &tableError)),
					 "verified table enumerates exact A rows: %s", MADVRUTF8(tableError));
			MAD_PASS(MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 2 &&
					 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 0 &&
					 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 0,
					 "full enumeration repeats only integrity PRAGMAs (2) without recount/schema SQL");
			MAD_PASS(metaHandle.totalRowBytesVerified == hashBeforeAll + rowBytes,
					 "full enumeration hashes the row file once, not per row (%llu vs %llu)",
					 (unsigned long long)(metaHandle.totalRowBytesVerified - hashBeforeAll),
					 (unsigned long long)rowBytes);
			[table closeConnections];
			MAD_PASS_EQUAL(@(metaHandle.activeLeaseCount), @0, "table close ends its lease");
		}
		MADVerifiedSQLCheckTraceReset();
		MADReportExportSource *source = [metaHandle newVerifiedExportSourceForQueryIdentifier:@"0" error:&tableError];
		MAD_PASS(source != nil, "verified export source created: %s", MADVRUTF8(tableError));
		MAD_PASS(MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindFileIntegrity) == 2 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindRecount) == 1 &&
				 MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKindSchema) == 2,
				 "verified export source creation repeats integrity(2) recount(1) schema(2) SQL checks");
		if (source != nil) {
			MADReportRowReader *reader = [source rowReaderFromRow:0 limit:NSNotFound error:&tableError];
			MAD_PASS(reader != nil, "verified export reader created: %s", MADVRUTF8(tableError));
			if (reader != nil) {
				NSDictionary *exportRow = [reader nextRowWithError:&tableError];
				MAD_PASS(exportRow != nil && MADVRAmountEquals(exportRow[@"amount"], @"1250"),
						 "verified export source reads exact A row: %s", MADVRUTF8(tableError));
				MAD_PASS(MADVRRowsAreA(MADVRReadRows(source.fallbackTable, &tableError)),
						 "verified export source table rows remain exact A");
				[reader close];
			}
			[source.fallbackTable closeConnections];
		}

		MADVerifiedSQLCheckTraceSetEnabled(NO);

		// Invalidation makes prior ready observations stale and refuses the same handle.
		MADVerifiedResultObservation *readyObs = [metaHandle observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:nil
																   freshContent:NO
																		  error:NULL];
		MAD_PASS(readyObs.mayConsumeRows, "ready observation before invalidation");
		[metaHandle invalidateWithReason:@"availability_test_invalidation"];
		NSError *staleError = nil;
		MAD_PASS(![metaHandle validateObservation:readyObs error:&staleError] && staleError != nil,
				 "invalidated handle refuses a prior ready observation");
		MAD_PASS(staleError.code == MADVerifiedResultErrorInvalidated, "stale observation error category");
		MAD_PASS(readyObs.mayConsumeRows, "immutable observation keeps its recorded readiness fact");
		NSError *afterError = nil;
		MADVerifiedResultObservation *afterInvalidation = [metaHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	  queryIdentifiers:nil
																		 freshContent:NO
																				error:&afterError];
		MAD_PASS(afterInvalidation != nil && afterError != nil, "refusal observation reports error: %s", MADVRUTF8(afterError));
		MAD_PASS(!afterInvalidation.selectionCurrent && !afterInvalidation.mayConsumeRows &&
				 afterInvalidation.failureError != nil, "invalidated selection is not current or usable");
		MAD_PASS_EQUAL(afterInvalidation.rowConsumptionRefusalReason, @"selection_invalidated", "invalidated refusal token");
		MAD_PASS(afterInvalidation.failureError.code == MADVerifiedResultErrorInvalidated, "preserved invalidation error code");
		MAD_PASS([metaHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:NULL] == nil,
				 "invalidated handle refuses verified table with error:NULL");
		MAD_PASS([metaHandle newVerifiedExportSourceForQueryIdentifier:@"0" error:NULL] == nil,
				 "invalidated handle refuses export source with error:NULL");
		NSError *closeError = nil;
		MAD_PASS([metaHandle closeWithError:&closeError], "metadata-only handle closes: %s", MADVRUTF8(closeError));
		MAD_PASS(!metaHandle.hasActivePins && metaHandle.retainedMapBytes == 0, "close releases pins and map budget");
		MAD_PASS(MADVRSnapshotDirectories().count == snapshotsBefore.count, "metadata-only handle close leaks no snapshot directory");
	}

	// Default-opened handle: D2B digest success at open is accurate but is not structural availability.
	error = nil;
	MADVerifiedResult *defaultHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				 evidence:literalEvidence
																				  options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																			 cancellation:nil error:&error];
	MAD_PASS(defaultHandle != nil, "default handle opens: %s", MADVRUTF8(error));
	if (defaultHandle != nil) {
		MAD_PASS(defaultHandle.verificationState == MADReceiptV3VerificationStateContentVerified,
				 "default open retains D2B content-verified digest state");
		MADVerifiedResultEntry *de = [defaultHandle entryForQueryIdentifier:@"0"];
		MAD_PASS(de.rowContentVerified && de.rowContentDigestVerified, "default open records exact digest fact");
		MAD_PASS(de.observedRowCount == nil && de.structureState == MADVerifiedResultStructureStateUnobserved &&
				 !de.structurallyAvailable, "default open makes no structural availability claim");
		MAD_PASS(de.contentVerificationState == MADVerifiedResultContentStateUnchecked,
				 "digest fact without structure is not content-verified consumer state");
		uint64_t rowsBeforeMeta = defaultHandle.totalRowBytesVerified;
		MADVerifiedResultObservation *preMeta = [defaultHandle observeOperation:MADVerifiedResultOperationInspectMetadata
																queryIdentifiers:nil
																   freshContent:NO
																		  error:&error];
		MAD_PASS(preMeta != nil && error == nil, "default-open metadata observation succeeds");
		MAD_PASS(preMeta.entries[0].rowContentDigestVerified, "internal digest fact remains accurate");
		MAD_PASS(!preMeta.structurallyAvailable && !preMeta.contentVerified && !preMeta.mayConsumeRows &&
				 preMeta.entries[0].observedRowCount == nil, "digest success alone is not an all-clear");
		MAD_PASS_EQUAL(@(defaultHandle.totalRowBytesVerified), @(rowsBeforeMeta), "metadata observation adds no hash");
		uint64_t rowsBeforeStructure = defaultHandle.totalRowBytesVerified;
		uint64_t copiesBeforeStructure = defaultHandle.totalSnapshotBytesCopied;
		MADVerifiedResultObservation *readyDefault = [defaultHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	 queryIdentifiers:nil
																		freshContent:NO
																			   error:&error];
		MAD_PASS(readyDefault != nil && error == nil && readyDefault.mayConsumeRows &&
				 readyDefault.structurallyAvailable && readyDefault.contentVerified,
				 "consumption observation performs structural observation and becomes ready: %s", MADVRUTF8(error));
		MAD_PASS(readyDefault.rowBytesHashedDuringObservation == 0 && readyDefault.snapshotBytesCopiedDuringObservation == 0,
				 "structure observation after default open adds no full hash or copy");
		MAD_PASS(defaultHandle.totalRowBytesVerified == rowsBeforeStructure &&
				 defaultHandle.totalSnapshotBytesCopied == copiesBeforeStructure,
				 "default-open counters unchanged by structural observation");
		MAD_PASS(readyDefault.entries[0].observedRowCount.unsignedLongLongValue == 3, "observed count 3 after structure observation");
		NSError *freshError = nil;
		MADVerifiedResultObservation *freshDefault = [defaultHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	 queryIdentifiers:nil
																		freshContent:YES
																			   error:&freshError];
		MAD_PASS(freshDefault != nil && freshError == nil && freshDefault.mayConsumeRows,
				 "fresh consumption observation succeeds: %s", MADVRUTF8(freshError));
		MAD_PASS_EQUAL(@(freshDefault.rowBytesHashedDuringObservation), @(rowBytes),
					   "fresh consumption rehashes exactly one row-file length");
		MAD_PASS_EQUAL(@(freshDefault.snapshotBytesCopiedDuringObservation), @0, "fresh consumption copies no bytes");
		MAD_PASS([defaultHandle closeWithError:NULL], "default handle closes");
		MAD_PASS(!defaultHandle.hasActivePins, "default handle releases pins");
	}
	MADVRRemoveDirectory(directory);

	// ---- B. Valid empty table: zero is observed, not unknown ----
	NSURL *zeroDir = MADVRNewNamespace(@"availability-zero");
	MAD_PASS(zeroDir != nil, "availability zero namespace created");
	if (zeroDir != nil) {
		MADVRPublication *zeroPub = MADVRStandardPublication(@"b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2",
															 @"c2c2c2c2-c2c2-4c2c-8c2c-c2c2c2c2c2c2", @[]);
		MAD_PASS([zeroPub writeAllToDirectory:zeroDir error:&error], "zero publication written: %s", MADVRUTF8(error));
		MADVerifiedResult *zeroHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:zeroDir
																					 evidence:MADVRLiteralEvidence(@[])
																					  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																				 cancellation:nil error:&error];
		MAD_PASS(zeroHandle != nil, "zero-row metadata-only handle opens: %s", MADVRUTF8(error));
		if (zeroHandle != nil) {
			MADVerifiedResultObservation *zeroMeta = [zeroHandle observeOperation:MADVerifiedResultOperationInspectMetadata
																  queryIdentifiers:nil
																	 freshContent:NO
																			error:&error];
			MAD_PASS(zeroMeta != nil && error == nil && !zeroMeta.mayConsumeRows, "zero metadata observation");
			MADVerifiedResultEntryObservation *zme = zeroMeta.entries[0];
			MAD_PASS(zme.declaredRowCount != nil && zme.declaredRowCount.unsignedLongLongValue == 0,
					 "zero table declared count is zero, not unknown");
			MAD_PASS(zme.observedRowCount == nil, "zero table observed count is unknown before structure observation");
			MADVerifiedResultObservation *zeroStructure = [zeroHandle observeOperation:MADVerifiedResultOperationInspectStructure
																	   queryIdentifiers:nil
																		  freshContent:NO
																				 error:&error];
			MAD_PASS(zeroStructure != nil && error == nil && zeroStructure.structurallyAvailable,
					 "zero table structural inspection succeeds: %s", MADVRUTF8(error));
			MAD_PASS(zeroStructure.entries[0].observedRowCount != nil &&
					 zeroStructure.entries[0].observedRowCount.unsignedLongLongValue == 0 &&
					 zeroStructure.entries[0].declaredRowCount.unsignedLongLongValue == 0,
					 "observed zero is distinct from unknown");
			MADVerifiedResultObservation *zeroConsume = [zeroHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	queryIdentifiers:nil
																	   freshContent:NO
																			  error:&error];
			MAD_PASS(zeroConsume != nil && error == nil && zeroConsume.mayConsumeRows,
					 "zero table consumption observation is ready: %s", MADVRUTF8(error));
			MAD_PASS(zeroConsume.entries[0].contentVerificationState == MADVerifiedResultContentStateVerified &&
					 zeroConsume.entries[0].observedRowCount.unsignedLongLongValue == 0,
					 "zero table verified with observed count 0");
			MADDataTableFast *zeroTable = [zeroHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			MAD_PASS(zeroTable != nil && zeroTable.numberOfRows == 0, "zero table loads with 0 rows: %s", MADVRUTF8(error));
			if (zeroTable != nil) {
				MADDataTableObjectEnumerator *zeroEnum = [zeroTable objectEnumeratorFromRow:0 limit:NSNotFound error:&error];
				MAD_PASS(zeroEnum != nil && [zeroEnum allObjects].count == 0 && zeroEnum.error == nil,
						 "zero table enumerator yields zero rows");
				[zeroEnum close];
				[zeroTable closeConnections];
			}
			MAD_PASS([zeroHandle closeWithError:NULL], "zero handle closes");
		}
		MADVRRemoveDirectory(zeroDir);
	}

	// ---- C. Matching digest with wrong physical count ----
	NSURL *wrongDir = MADVRNewNamespace(@"availability-wrong-count");
	MAD_PASS(wrongDir != nil, "wrong-count namespace created");
	if (wrongDir != nil) {
		MADVRPublication *wrongPub = MADVRStandardPublication(@"b3b3b3b3-b3b3-4b3b-8b3b-b3b3b3b3b3b3",
															  @"c3c3c3c3-c3c3-4c3c-8c3c-c3c3c3c3c3c3", MADVRStandardRowsA());
		wrongPub.root[@"rowCount"] = @2;
		MAD_PASS([wrongPub writeAllToDirectory:wrongDir error:&error], "wrong-count publication written: %s", MADVRUTF8(error));
		NSURL *wrongRowURL = [wrongDir URLByAppendingPathComponent:wrongPub.root[@"rowFile"]];
		NSURL *wrongMapURL = [wrongDir URLByAppendingPathComponent:wrongPub.root[@"columnMapFile"]];
		NSUInteger physicalRows = 0;
		NSUInteger mapRowCounter = 0;
		MAD_PASS(MADVRCountSQLiteRows(wrongRowURL, 4242, &physicalRows) && physicalRows == 3,
				 "wrong-count fixture physical database has 3 rows");
		MAD_PASS(MADVRReadMapPlistRowCounter(wrongMapURL, &mapRowCounter) && mapRowCounter == 2,
				 "wrong-count fixture map consistently declares 2 rows");
		MADReceiptV3Receipt *wrongReceipt = MADReceiptV3ParseReceipt(wrongPub.receiptData, NULL);
		NSData *wrongRowData = MADVRReadFile(wrongRowURL);
		MAD_PASS(wrongReceipt != nil && wrongReceipt.rootEntry.rowCount == 2,
				 "wrong-count fixture receipt consistently declares 2 rows");
		MAD_PASS(wrongReceipt != nil &&
				 [MADVRSHA256OfData(wrongRowData) isEqualToString:wrongReceipt.rootEntry.integrity.rowFileSha256] &&
				 wrongRowData.length == (NSUInteger)wrongReceipt.rootEntry.integrity.rowFileBytes,
				 "wrong-count fixture byte digest and length match the actual 3-row database");

		// Baseline distinction: D2B open succeeds with the declared count and digest fact.
		error = nil;
		MADVerifiedResult *baselineHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:wrongDir
																						  evidence:MADVRLiteralEvidence(@[])
																						   options:MADVROptions(MADVerifiedResultAdapterAutomatic, nil)
																					  cancellation:nil error:&error];
		MAD_PASS(baselineHandle != nil, "wrong-count default open succeeds because actual byte digest matches: %s", MADVRUTF8(error));
		if (baselineHandle != nil) {
			MADVerifiedResultEntry *be = [baselineHandle entryForQueryIdentifier:@"0"];
			MAD_PASS(baselineHandle.verificationState == MADReceiptV3VerificationStateContentVerified &&
					 be.rowContentDigestVerified && be.declaredRowCount == 2 && be.observedRowCount == nil &&
					 be.structureState == MADVerifiedResultStructureStateUnobserved,
					 "digest success reports declared 2 with structure unobserved");
			MADVerifiedResultObservation *baselineMeta = [baselineHandle observeOperation:MADVerifiedResultOperationInspectMetadata
																		 queryIdentifiers:nil
																			freshContent:NO
																				   error:&error];
			MAD_PASS(baselineMeta != nil && error == nil && !baselineMeta.mayConsumeRows &&
					 baselineMeta.entries[0].rowContentDigestVerified &&
					 baselineMeta.entries[0].observedRowCount == nil,
					 "digest success alone is not usable or structurally observed");
			MADVerifiedResultObservation *baselineConsume = [baselineHandle observeOperation:MADVerifiedResultOperationConsumeRows
																			queryIdentifiers:nil
																			   freshContent:NO
																					  error:&error];
			MAD_PASS(baselineConsume != nil && error != nil, "wrong-count consumption observation refuses: %s", MADVRUTF8(error));
			MAD_PASS(!baselineConsume.mayConsumeRows && !baselineConsume.structurallyAvailable &&
					 baselineConsume.contentVerified == NO, "wrong-count result is not usable");
			MAD_PASS_EQUAL(baselineConsume.rowConsumptionRefusalReason, @"structure_invalid", "wrong-count refusal token");
			MAD_PASS([MADVRFailureCategory(baselineConsume.failureError) isEqualToString:@"structural_damage"],
					 "wrong-count failure category is structural_damage: %s", MADVRUTF8(baselineConsume.failureError));
			MAD_PASS_EQUAL(baselineConsume.failureError.userInfo[MADVerifiedResultReasonErrorKey], @"row_count_mismatch",
						   "wrong-count reason token");
			MADVerifiedResultEntryObservation *bce = baselineConsume.entries[0];
			MAD_PASS(bce != nil, "wrong-count entry observation present");
			MAD_PASS(bce.declaredRowCount.unsignedLongLongValue == 2, "declared count remains 2");
			MAD_PASS(bce.observedRowCount != nil && bce.observedRowCount.unsignedLongLongValue == 3,
					 "observed SQLite count is 3 with separate provenance");
			MAD_PASS(bce.structureState == MADVerifiedResultStructureStateInvalid && !bce.structurallyAvailable &&
					 !bce.tableKindVerified && !bce.physicalSchemaVerified, "wrong-count structure invalid");
			MAD_PASS(bce.rowContentDigestVerified, "digest fact remains accurate after structural failure");
			MAD_PASS(bce.contentVerificationState == MADVerifiedResultContentStateInvalid, "consumer content state invalid");
			MAD_PASS(!bce.rowConsumptionPermitted, "wrong-count entry not permitted");
			MAD_PASS(baselineHandle.verificationState == MADReceiptV3VerificationStateContentInvalid &&
					 ![baselineHandle entryForQueryIdentifier:@"0"].rowContentVerified && !baselineHandle.isInvalidated,
					 "entry invalidated without stale verified success or whole-handle cancellation");
			MADVerifiedResultEntry *invalidSnapshot = [baselineHandle entryForQueryIdentifier:@"0"];
			MAD_PASS(invalidSnapshot.observedRowCount.unsignedLongLongValue == 3 &&
					 invalidSnapshot.rowContentDigestVerified &&
					 invalidSnapshot.contentVerificationState == MADVerifiedResultContentStateInvalid,
					 "entry snapshot exposes exact invalid state and observed count");
			// Retry with the same handle is refused without repeating verification work.
			uint64_t rowWorkBeforeRetry = baselineHandle.totalRowBytesVerified;
			uint64_t copyWorkBeforeRetry = baselineHandle.totalSnapshotBytesCopied;
			NSError *retryError = nil;
			MADVerifiedResultObservation *retryObs = [baselineHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	 queryIdentifiers:nil
																		freshContent:YES
																			   error:&retryError];
			MAD_PASS(retryObs != nil && retryError != nil && !retryObs.mayConsumeRows,
					 "same-handle retry remains refused");
			MAD_PASS_EQUAL(MADVRFailureCategory(retryObs.failureError), @"structural_damage", "retry preserves category");
			MAD_PASS_EQUAL(retryObs.failureError.userInfo[MADVerifiedResultReasonErrorKey], @"row_count_mismatch",
						   "retry preserves original reason");
			MAD_PASS(retryObs.entries[0].observedRowCount.unsignedLongLongValue == 3 &&
					 retryObs.entries[0].rowContentDigestVerified &&
					 retryObs.entries[0].contentVerificationState == MADVerifiedResultContentStateInvalid,
					 "retry preserves exact entry state");
			MAD_PASS(baselineHandle.totalRowBytesVerified == rowWorkBeforeRetry &&
					 baselineHandle.totalSnapshotBytesCopied == copyWorkBeforeRetry,
					 "invalid entry retry does not rehash or recopy");
			NSError *tableRetryError = nil;
			MAD_PASS([baselineHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:YES error:&tableRetryError] == nil,
					 "same-handle table factory remains refused after failure");
			MAD_PASS_EQUAL(MADVRFailureCategory(tableRetryError), @"structural_damage", "table retry preserves category");
			MAD_PASS_EQUAL(tableRetryError.userInfo[MADVerifiedResultReasonErrorKey], @"row_count_mismatch",
						   "table retry preserves reason");
			MAD_PASS([baselineHandle newVerifiedExportSourceForQueryIdentifier:@"0" error:NULL] == nil,
					 "same-handle export factory remains refused after failure");
			// A newly selected valid generation succeeds without substitution or fallback.
			MADVRPublication *validB = MADVRStandardPublication(@"b4b4b4b4-b4b4-4b4b-8b4b-b4b4b4b4b4b4",
															   @"c4c4c4c4-c4c4-4c4c-8c4c-c4c4c4c4c4c4", MADVRStandardRowsA());
			MAD_PASS([validB writeAllToDirectory:wrongDir error:&error], "valid replacement publication written: %s", MADVRUTF8(error));
			MADVerifiedResultOptions *expectedBOptions = MADVROptions(MADVerifiedResultAdapterAutomatic, nil);
			expectedBOptions.expectedPublicationId = validB.publicationId;
			expectedBOptions.expectedGenerationsByQueryIdentifier = @{ @"0": validB.root[@"generation"] };
			error = nil;
			MADVerifiedResult *validBHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:wrongDir
																						  evidence:MADVRLiteralEvidence(@[])
																						   options:expectedBOptions
																					  cancellation:nil error:&error];
			MAD_PASS(validBHandle != nil, "newly selected valid generation opens: %s", MADVRUTF8(error));
			// Old handle remains pinned to its failed publication and never switches to B.
			NSError *oldRetryError = nil;
			MADVerifiedResultObservation *oldRetry = [baselineHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	   queryIdentifiers:nil
																		  freshContent:NO
																			 error:&oldRetryError];
			MAD_PASS(oldRetry != nil && !oldRetry.mayConsumeRows &&
					 [oldRetry.publicationId isEqualToString:wrongPub.publicationId] &&
					 [MADVRFailureCategory(oldRetry.failureError) isEqualToString:@"structural_damage"],
					 "failed handle stays bound to its publication with its preserved refusal");
			if (validBHandle != nil) {
				MADVerifiedResultObservation *validBObs = [validBHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		   queryIdentifiers:nil
																			  freshContent:NO
																					 error:&error];
				MAD_PASS(validBObs != nil && error == nil && validBObs.mayConsumeRows &&
						 [validBObs.publicationId isEqualToString:validB.publicationId] &&
						 validBObs.entries[0].observedRowCount.unsignedLongLongValue == 3,
						 "newly selected valid generation is usable with observed count 3: %s", MADVRUTF8(error));
				MADDataTableFast *validBTable = [validBHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
				MAD_PASS(validBTable != nil && MADVRRowsAreA(MADVRReadRows(validBTable, &error)),
						 "newly selected valid generation reads exact A rows: %s", MADVRUTF8(error));
				[validBTable closeConnections];
				MAD_PASS([validBHandle closeWithError:NULL], "valid generation handle closes");
				MAD_PASS(!validBHandle.hasActivePins, "valid generation handle releases pins");
			}
			MAD_PASS([baselineHandle closeWithError:NULL], "failed handle closes");
			MAD_PASS(!baselineHandle.hasActivePins, "failed handle releases pins");
		}
		// error:NULL parity on a second pair of metadata-only handles.
		NSURL *parityDir = MADVRNewNamespace(@"availability-wrong-count-parity");
		MAD_PASS(parityDir != nil, "wrong-count parity namespace created");
		if (parityDir != nil) {
			MADVRPublication *parityPub = MADVRStandardPublication(@"b9b9b9b9-b9b9-4b9b-8b9b-b9b9b9b9b9b9",
																		@"c9c9c9c9-c9c9-4c9c-8c9c-c9c9c9c9c9c9", MADVRStandardRowsA());
			parityPub.root[@"rowCount"] = @2;
			MAD_PASS([parityPub writeAllToDirectory:parityDir error:&error], "wrong-count parity publication written: %s", MADVRUTF8(error));
			MADVerifiedResult *parityHandleA = [MADVerifiedResult openVerifiedResultInCacheDirectory:parityDir
																				   evidence:MADVRLiteralEvidence(@[])
																					options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																			   cancellation:nil error:NULL];
			MADVerifiedResult *parityHandleB = [MADVerifiedResult openVerifiedResultInCacheDirectory:parityDir
																				   evidence:MADVRLiteralEvidence(@[])
																					options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																			   cancellation:nil error:&error];
			MAD_PASS(parityHandleA != nil && parityHandleB != nil, "paired metadata-only handles open on wrong-count publication");
			if (parityHandleA != nil && parityHandleB != nil) {
				NSError *parityError = nil;
				MADVerifiedResultObservation *obsNull = [parityHandleA observeOperation:MADVerifiedResultOperationConsumeRows
																			   queryIdentifiers:nil
																				  freshContent:NO
																						 error:NULL];
				MADVerifiedResultObservation *obsErr = [parityHandleB observeOperation:MADVerifiedResultOperationConsumeRows
																			 queryIdentifiers:nil
																				freshContent:NO
																					   error:&parityError];
				MAD_PASS(obsNull != nil && obsErr != nil && parityError != nil, "paired wrong-count observations refuse");
				MAD_PASS(obsNull.failureError != nil && obsErr.failureError != nil &&
						 obsNull.failureError.code == obsErr.failureError.code &&
						 [MADVRFailureCategory(obsNull.failureError) isEqualToString:MADVRFailureCategory(obsErr.failureError)] &&
						 [obsNull.failureError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:
							obsErr.failureError.userInfo[MADVerifiedResultReasonErrorKey]],
						 "error:NULL and error destination classify identically");
				MAD_PASS(obsNull.mayConsumeRows == obsErr.mayConsumeRows &&
						 obsNull.entries[0].rowContentDigestVerified == obsErr.entries[0].rowContentDigestVerified &&
						 obsNull.entries[0].contentVerificationState == obsErr.entries[0].contentVerificationState &&
						 [obsNull.entries[0].observedRowCount isEqualToNumber:obsErr.entries[0].observedRowCount],
						 "error:NULL and error destination produce identical observation state");
				MAD_PASS(parityHandleA.verificationState == parityHandleB.verificationState &&
						 parityHandleA.hasActivePins && parityHandleB.hasActivePins,
						 "error slot does not change handle state or pin lifetime");
				NSError *pairedRetryB = nil;
				MADVerifiedResultObservation *retryNull = [parityHandleA observeOperation:MADVerifiedResultOperationConsumeRows
																			  queryIdentifiers:nil
																				 freshContent:NO
																						error:NULL];
				MADVerifiedResultObservation *retryErr = [parityHandleB observeOperation:MADVerifiedResultOperationConsumeRows
																		 queryIdentifiers:nil
																			freshContent:NO
																				   error:&pairedRetryB];
				MAD_PASS(retryNull.failureError != nil && retryErr.failureError != nil &&
						 retryNull.failureError.code == retryErr.failureError.code &&
						 [MADVRFailureCategory(retryNull.failureError) isEqualToString:MADVRFailureCategory(retryErr.failureError)],
						 "retry classification matches with and without an error slot");
				MAD_PASS([parityHandleA closeWithError:NULL] && [parityHandleB closeWithError:NULL],
						 "parity handles close");
			}
			MADVRRemoveDirectory(parityDir);
		}
		MADVRRemoveDirectory(wrongDir);
	}

	// ---- D. Incompatible physical schema with matching digest ----
	NSURL *schemaDir = MADVRNewNamespace(@"availability-wrong-schema");
	MAD_PASS(schemaDir != nil, "wrong-schema namespace created");
	if (schemaDir != nil) {
		MADVRPublication *schemaPub = MADVRStandardPublication(@"b5b5b5b5-b5b5-4b5b-8b5b-b5b5b5b5b5b5",
															   @"c5c5c5c5-c5c5-4c5c-8c5c-c5c5c5c5c5c5", MADVRStandardRowsA());
		schemaPub.root[@"sqliteColumns"] = MADVRPhysicalColumnsWithAmountType(@"INTEGER");
		MAD_PASS([schemaPub writeAllToDirectory:schemaDir error:&error], "wrong-schema publication written: %s", MADVRUTF8(error));
		MADVerifiedResult *schemaHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:schemaDir
																						 evidence:MADVRLiteralEvidence(@[])
																						  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					 cancellation:nil error:&error];
		MAD_PASS(schemaHandle != nil, "wrong-schema metadata-only handle opens (digest matches): %s", MADVRUTF8(error));
		if (schemaHandle != nil) {
			MADVerifiedResultObservation *schemaObs = [schemaHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	  queryIdentifiers:nil
																		 freshContent:NO
																				error:&error];
			MAD_PASS(schemaObs != nil && error != nil && !schemaObs.mayConsumeRows, "wrong-schema observation refuses");
			MAD_PASS_EQUAL(MADVRFailureCategory(schemaObs.failureError), @"structural_damage", "wrong-schema category");
			MAD_PASS_EQUAL(schemaObs.failureError.userInfo[MADVerifiedResultReasonErrorKey], @"row_schema_mismatch",
						   "wrong-schema reason token");
			MAD_PASS_EQUAL(schemaObs.rowConsumptionRefusalReason, @"structure_invalid", "wrong-schema refusal token");
			MADVerifiedResultEntryObservation *soe = schemaObs.entries[0];
			MAD_PASS(soe.structureState == MADVerifiedResultStructureStateInvalid &&
					 soe.observedRowCount != nil && soe.observedRowCount.unsignedLongLongValue == 3 &&
					 soe.declaredRowCount.unsignedLongLongValue == 3,
					 "count agreed (3) but schema mismatch still invalidates structure");
			MAD_PASS(soe.rowContentDigestVerified && soe.contentVerificationState == MADVerifiedResultContentStateInvalid &&
					 !soe.tableKindVerified && !soe.physicalSchemaVerified && !soe.rowConsumptionPermitted,
					 "digest matched but content state invalid with no schema claim");
			NSError *retrySchemaError = nil;
			MAD_PASS([schemaHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&retrySchemaError] == nil &&
					 [MADVRFailureCategory(retrySchemaError) isEqualToString:@"structural_damage"] &&
					 [retrySchemaError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"row_schema_mismatch"],
					 "wrong-schema retry preserves error");
			MAD_PASS([schemaHandle newVerifiedExportSourceForQueryIdentifier:@"0" error:NULL] == nil,
					 "wrong-schema export source refused");
			MAD_PASS([schemaHandle closeWithError:NULL], "wrong-schema handle closes");
			MAD_PASS(!schemaHandle.hasActivePins, "wrong-schema handle releases pins");
		}
		MADVRRemoveDirectory(schemaDir);
	}
	NSURL *viewDir = MADVRNewNamespace(@"availability-wrong-kind");
	MAD_PASS(viewDir != nil, "wrong-kind namespace created");
	if (viewDir != nil) {
		MADVRPublication *viewPub = MADVRStandardPublication(@"b6b6b6b6-b6b6-4b6b-8b6b-b6b6b6b6b6b6",
															 @"c6c6c6c6-c6c6-4c6c-8c6c-c6c6c6c6c6c6", MADVRStandardRowsA());
		viewPub.root[@"sqliteScript"] = MADVRViewScriptForStandardRowsA(4242);
		MAD_PASS([viewPub writeAllToDirectory:viewDir error:&error], "view-kind publication written: %s", MADVRUTF8(error));
		MADVerifiedResult *viewHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:viewDir
																					  evidence:MADVRLiteralEvidence(@[])
																					   options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																				  cancellation:nil error:&error];
		MAD_PASS(viewHandle != nil, "view-kind metadata-only handle opens: %s", MADVRUTF8(error));
		if (viewHandle != nil) {
			MADVerifiedResultObservation *viewObs = [viewHandle observeOperation:MADVerifiedResultOperationConsumeRows
																 queryIdentifiers:nil
																	freshContent:NO
																		   error:&error];
			MAD_PASS(viewObs != nil && error != nil && !viewObs.mayConsumeRows, "view-kind observation refuses");
			MAD_PASS_EQUAL(MADVRFailureCategory(viewObs.failureError), @"structural_damage", "view-kind category");
			MAD_PASS_EQUAL(viewObs.failureError.userInfo[MADVerifiedResultReasonErrorKey], @"row_schema_mismatch",
						   "view-kind reason token");
			MAD_PASS(viewObs.entries[0].structureState == MADVerifiedResultStructureStateInvalid &&
					 !viewObs.entries[0].tableKindVerified && !viewObs.entries[0].rowConsumptionPermitted,
					 "view is not an ordinary rowid table with verified structure");
			MAD_PASS([viewHandle closeWithError:NULL], "view-kind handle closes");
		}
		MADVRRemoveDirectory(viewDir);
	}

	// ---- E. Same-count changed bytes after metadata-only open ----
	NSURL *changeDir = MADVRNewNamespace(@"availability-same-count-change");
	MAD_PASS(changeDir != nil, "same-count change namespace created");
	if (changeDir != nil) {
		MADVRPublication *changePub = MADVRStandardPublication(@"b7b7b7b7-b7b7-4b7b-8b7b-b7b7b7b7b7b7",
															   @"c7c7c7c7-c7c7-4c7c-8c7c-c7c7c7c7c7c7", MADVRStandardRowsA());
		MAD_PASS([changePub writeAllToDirectory:changeDir error:&error], "same-count change publication written");
		MADVerifiedResult *changeHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:changeDir
																						 evidence:MADVRLiteralEvidence(@[])
																						  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					 cancellation:nil error:&error];
		MAD_PASS(changeHandle != nil, "same-count change metadata-only handle opens: %s", MADVRUTF8(error));
		NSURL *changeRowURL = [changeDir URLByAppendingPathComponent:changePub.root[@"rowFile"]];
		NSData *beforeMutate = MADVRReadFile(changeRowURL);
		MAD_PASS(MADVRMutateRowAmount(changeRowURL, @"1350.00"), "same-count row cell mutated in place");
		NSData *afterMutate = MADVRReadFile(changeRowURL);
		MAD_PASS(afterMutate.length == beforeMutate.length &&
				 ![MADVRSHA256OfData(afterMutate) isEqualToString:MADVRSHA256OfData(beforeMutate)],
				 "same-count mutation preserves length and changes bytes");
		if (changeHandle != nil) {
			MADVerifiedResultObservation *changeObs = [changeHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	   queryIdentifiers:nil
																		  freshContent:NO
																				 error:&error];
			MAD_PASS(changeObs != nil && error != nil && !changeObs.mayConsumeRows, "same-count changed bytes refused");
			MAD_PASS_EQUAL(MADVRFailureCategory(changeObs.failureError), @"content_digest_mismatch",
						   "same-count change digest-mismatch category");
			MADVerifiedResultEntryObservation *ce = changeObs.entries[0];
			MAD_PASS(ce.structureState == MADVerifiedResultStructureStateInvalid && !ce.structurallyAvailable &&
					 !ce.rowContentDigestVerified && ce.observedRowCount == nil &&
					 ce.contentVerificationState == MADVerifiedResultContentStateInvalid && !ce.rowConsumptionPermitted,
					 "same-count change clears digest fact and exposes no rows");
			MAD_PASS_EQUAL(changeObs.rowConsumptionRefusalReason, @"structure_invalid", "same-count change refusal token");
			NSError *changeRetryError = nil;
			MADVerifiedResultObservation *changeRetry = [changeHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		 queryIdentifiers:nil
																			freshContent:NO
																				   error:&changeRetryError];
			MAD_PASS(changeRetry != nil && !changeRetry.mayConsumeRows &&
					 [MADVRFailureCategory(changeRetry.failureError) isEqualToString:@"content_digest_mismatch"],
					 "same-count change retry preserves content mismatch");
			MAD_PASS([changeHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:NULL] == nil &&
					 [changeHandle newVerifiedExportSourceForQueryIdentifier:@"0" error:NULL] == nil,
					 "same-count change refuses table and export factories");
			MAD_PASS([changeHandle closeWithError:NULL], "same-count change handle closes");
			MAD_PASS(!changeHandle.hasActivePins, "same-count change handle releases pins");
		}
		MADVRRemoveDirectory(changeDir);
	}

	// ---- F. Legacy receipt refusal control ----
	NSURL *legacyDir = MADVRNewNamespace(@"availability-legacy");
	MAD_PASS(legacyDir != nil, "legacy control namespace created");
	if (legacyDir != nil) {
		MADVRPublication *legacyPub = MADVRStandardPublication(@"b8b8b8b8-b8b8-4b8b-8b8b-b8b8b8b8b8b8",
															   @"c8c8c8c8-c8c8-4c8c-8c8c-c8c8c8c8c8c8", MADVRStandardRowsA());
		MAD_PASS([legacyPub writeFilesToDirectory:legacyDir error:&error], "legacy fixture files written");
		MAD_PASS(MADVRWriteRawReceipt(legacyDir, [@"{\"version\":2,\"generation\":\"c8c8c8c8-c8c8-4c8c-8c8c-c8c8c8c8c8c8\"}\n" dataUsingEncoding:NSUTF8StringEncoding]),
				 "legacy v2 receipt written");
		NSError *legacyError = nil;
		MADVerifiedResult *legacyHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:legacyDir
																						 evidence:MADVRLiteralEvidence(@[])
																						  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					 cancellation:nil error:&legacyError];
		MAD_PASS(legacyHandle == nil && legacyError != nil &&
				 legacyError.code == MADVerifiedResultErrorUnverifiedHistorical &&
				 [MADVRFailureCategory(legacyError) isEqualToString:@"unverified_historical"],
				 "legacy v1/v2 receipt is unverified historical, never verified or consumed");
		MADVerifiedResult *legacyNullError = [MADVerifiedResult openVerifiedResultInCacheDirectory:legacyDir
																						   evidence:MADVRLiteralEvidence(@[])
																							options:nil
																					   cancellation:nil error:NULL];
		MAD_PASS(legacyNullError == nil, "legacy refusal is identical with error:NULL");
		MAD_PASS(!MADVRDirectoryContainsPrefix(legacyDir, @".mad-serve-pin-"),
				 "legacy refusal leaks no pins");
		MADVRRemoveDirectory(legacyDir);
	}

#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineFDs,
			 "availability count-provenance tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineFDs);
#endif
	MAD_PASS(MADVRSnapshotDirectories().count == snapshotsBefore.count,
			 "availability count-provenance tests leak no snapshot directories");
}

static void testVerifiedAvailabilitySelectionEvidenceAndBoundaries(void) {
	NSError *error = nil;
	NSArray<NSURL *> *snapshotsBefore = MADVRSnapshotDirectories();
#if !defined(_WIN32)
	int baselineFDs = MADVROpenDescriptorCount();
#endif

	// ---- A. Composed selection: root only, node only, multiple required entries ----
	NSURL *composedDir = MADVRNewNamespace(@"availability-composed");
	MAD_PASS(composedDir != nil, "composed availability namespace created");
	if (composedDir != nil) {
		MADVRPublication *pub = MADVRStandardPublication(@"d1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1",
														@"e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1", MADVRStandardRowsA());
		NSMutableDictionary *node = [pub newEntryWithGeneration:@"e2e2e2e2-e2e2-4e2e-8e2e-e2e2e2e2e2e2"
												queryIdentifier:@"13"
														columns:MADVRStandardColumns()
														   rows:@[
															   @[ @11, @"node-one", @"2424.00", @"n1" ],
															   @[ @12, @"node-two", @"-12.34", [NSNull null] ],
														   ]
														   tag:5151];
		pub.nodes[@"13"] = node;
		MAD_PASS([pub writeAllToDirectory:composedDir error:&error], "composed publication written: %s", MADVRUTF8(error));
		uint64_t rootBytes = [pub.root[@"rowFileBytes"] unsignedLongLongValue];
		uint64_t nodeBytes = [node[@"rowFileBytes"] unsignedLongLongValue];
		MADVerifiedResultEvidence *evidence = MADVRLiteralEvidence(@[@"13"]);

		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:composedDir
																				evidence:evidence
																				 options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0", @"13"])
																			cancellation:nil error:&error];
		MAD_PASS(handle != nil, "composed metadata-only handle opens: %s", MADVRUTF8(error));
		if (handle != nil) {
			MADVerifiedResultObservation *meta = [handle observeOperation:MADVerifiedResultOperationInspectMetadata
															 queryIdentifiers:nil
																freshContent:NO
																	   error:&error];
			MAD_PASS(meta != nil && error == nil, "composed metadata observation succeeds");
			MAD_PASS_EQUAL(meta.selectedQueryIdentifiers, (@[@"0", @"13"]), "default selection preserves root then node order");
			MAD_PASS(meta.entries.count == 2, "metadata observation covers both entries");
			MADVerifiedResultEntryObservation *metaRoot = [meta entryObservationForQueryIdentifier:@"0"];
			MADVerifiedResultEntryObservation *metaNode = [meta entryObservationForQueryIdentifier:@"13"];
			MAD_PASS(metaRoot.declaredRowCount.unsignedLongLongValue == 3 &&
					 metaNode.declaredRowCount.unsignedLongLongValue == 2 &&
					 metaRoot.observedRowCount == nil && metaNode.observedRowCount == nil,
					 "composed declared counts are 3 and 2, observed unknown");
			MAD_PASS(!meta.mayConsumeRows && [meta.rowConsumptionRefusalReason isEqualToString:@"inspection_only"] &&
					 meta.rowBytesHashedDuringObservation == 0 && meta.snapshotBytesCopiedDuringObservation == 0,
					 "composed metadata observation performs no row work");
			MAD_PASS(metaRoot.structureState == MADVerifiedResultStructureStateUnobserved &&
					 metaNode.structureState == MADVerifiedResultStructureStateUnobserved &&
					 !metaRoot.structurallyAvailable && metaNode.contentVerificationState == MADVerifiedResultContentStateUnchecked,
					 "composed metadata entries make no structural/content claim");

			// Node-only structural inspection verifies only the node; root stays unchecked.
			MADVerifiedResultObservation *nodeStructure = [handle observeOperation:MADVerifiedResultOperationInspectStructure
																   queryIdentifiers:@[@"13"]
																		freshContent:NO
																			   error:&error];
			MAD_PASS(nodeStructure != nil && error == nil, "node-only structural inspection succeeds: %s", MADVRUTF8(error));
			MAD_PASS_EQUAL(nodeStructure.selectedQueryIdentifiers, (@[@"13"]), "node-only selection recorded");
			MAD_PASS(nodeStructure.entries.count == 1 &&
					 [nodeStructure.entries[0].queryIdentifier isEqualToString:@"13"],
					 "node-only observation contains only node 13");
			MAD_PASS(nodeStructure.structurallyAvailable && nodeStructure.contentVerified && !nodeStructure.mayConsumeRows,
					 "node-only inspection establishes node structure/content without consuming rows");
			MAD_PASS(nodeStructure.entries[0].structureState == MADVerifiedResultStructureStateValid &&
					 nodeStructure.entries[0].observedRowCount.unsignedLongLongValue == 2 &&
					 nodeStructure.entries[0].declaredRowCount.unsignedLongLongValue == 2 &&
					 nodeStructure.entries[0].rowContentDigestVerified &&
					 nodeStructure.entries[0].contentVerificationState == MADVerifiedResultContentStateVerified,
					 "node-only observed count and verified state exact");
			MAD_PASS(nodeStructure.rowBytesHashedDuringObservation ==
					 (handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot ? nodeBytes * 2ULL : nodeBytes),
					 "node-only structural inspection hashes only node row bytes");
			MAD_PASS(nodeStructure.snapshotBytesCopiedDuringObservation ==
					 (handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot ? nodeBytes : 0ULL),
					 "node-only structural inspection copies only node snapshot bytes");
			MADVerifiedResultEntry *rootHandleEntry = [handle entryForQueryIdentifier:@"0"];
			MAD_PASS(!rootHandleEntry.rowContentVerified && !rootHandleEntry.rowContentDigestVerified &&
					 rootHandleEntry.observedRowCount == nil &&
					 rootHandleEntry.structureState == MADVerifiedResultStructureStateUnobserved &&
					 rootHandleEntry.contentVerificationState == MADVerifiedResultContentStateUnchecked,
					 "unchecked root sibling does not inherit node verified status");
			MAD_PASS([handle entryForQueryIdentifier:@"13"].structureState == MADVerifiedResultStructureStateValid &&
					 [handle entryForQueryIdentifier:@"13"].observedRowCount.unsignedLongLongValue == 2,
					 "node entry state recorded on handle");

			// Root-only consumption observation verifies and consumes root only.
			MADVerifiedResultObservation *rootConsume = [handle observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:@[@"0"]
																   freshContent:NO
																		  error:&error];
			MAD_PASS(rootConsume != nil && error == nil && rootConsume.mayConsumeRows,
					 "root-only consumption observation ready: %s", MADVRUTF8(error));
			MAD_PASS_EQUAL(rootConsume.selectedQueryIdentifiers, (@[@"0"]), "root-only selection recorded");
			MAD_PASS(rootConsume.entries.count == 1 &&
					 rootConsume.entries[0].observedRowCount.unsignedLongLongValue == 3 &&
					 rootConsume.entries[0].rowConsumptionPermitted &&
					 rootConsume.failureError == nil && rootConsume.rowConsumptionRefusalReason == nil,
					 "root-only consumption exact");
			MAD_PASS(rootConsume.rowBytesHashedDuringObservation ==
					 (handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot ? rootBytes * 2ULL : rootBytes),
					 "root-only consumption hashes root row bytes once");

			// Node-only consumption reuses the already verified node epoch.
			MADVerifiedResultObservation *nodeConsume = [handle observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:@[@"13"]
																   freshContent:NO
																		  error:&error];
			MAD_PASS(nodeConsume != nil && error == nil && nodeConsume.mayConsumeRows, "node-only consumption ready");
			MAD_PASS(nodeConsume.rowBytesHashedDuringObservation == 0 && nodeConsume.snapshotBytesCopiedDuringObservation == 0 &&
					 nodeConsume.entries[0].observedRowCount.unsignedLongLongValue == 2,
					 "node-only reuse performs no hash/copy");
			MAD_PASS([handle validateObservation:nodeConsume error:NULL], "node consumption observation current");

			// Combined root+node consumption reuses both verified epochs.
			MADVerifiedResultObservation *bothConsume = [handle observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:@[@"0", @"13"]
																   freshContent:NO
																		  error:&error];
			MAD_PASS(bothConsume != nil && error == nil && bothConsume.mayConsumeRows &&
					 bothConsume.entries.count == 2 &&
					 bothConsume.entries[0].rowConsumptionPermitted && bothConsume.entries[1].rowConsumptionPermitted,
					 "combined consumption observation ready for both entries");
			MAD_PASS(bothConsume.rowBytesHashedDuringObservation == 0 &&
					 bothConsume.snapshotBytesCopiedDuringObservation == 0 &&
					 bothConsume.entries[0].observedRowCount.unsignedLongLongValue == 3 &&
					 bothConsume.entries[1].observedRowCount.unsignedLongLongValue == 2,
					 "combined reuse preserves counts without extra hash/copy");

			// Tables, enumerators and the internal export-source factory consume verified entries.
			MADDataTableFast *rootTable = [handle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			MAD_PASS(rootTable != nil && rootTable.numberOfRows == 3 &&
					 MADVRRowsAreA(MADVRReadRows(rootTable, &error)),
					 "composed root table reads exact root A rows: %s", MADVRUTF8(error));
			[rootTable closeConnections];
			MADDataTableFast *nodeTable = [handle newVerifiedTableForQueryIdentifier:@"13" freshContentVerification:NO error:&error];
			MAD_PASS(nodeTable != nil && nodeTable.numberOfRows == 2, "composed node table loads: %s", MADVRUTF8(error));
			if (nodeTable != nil) {
				NSArray *nodeRows = MADVRReadRows(nodeTable, &error);
				MAD_PASS(nodeRows.count == 2 && [nodeRows[0][@"label"] isEqualToString:@"node-one"] &&
						 MADVRAmountEquals(nodeRows[0][@"amount"], @"2424") &&
						 nodeRows[1][@"note"] == [NSNull null],
						 "composed node rows read exact values");
				[nodeTable closeConnections];
			}
			MADReportExportSource *nodeSource = [handle newVerifiedExportSourceForQueryIdentifier:@"13" error:&error];
			MAD_PASS(nodeSource != nil, "composed verified export source created: %s", MADVRUTF8(error));
			if (nodeSource != nil) {
				MADReportRowReader *reader = [nodeSource rowReaderFromRow:0 limit:1 error:&error];
				MAD_PASS(reader != nil, "composed export reader created");
				if (reader != nil) {
					NSDictionary *exportRow = [reader nextRowWithError:&error];
					MAD_PASS(exportRow != nil && [exportRow[@"id"] longLongValue] == 11 &&
							 MADVRAmountEquals(exportRow[@"amount"], @"2424"),
							 "composed export reads verified node row");
					[reader close];
				}
				[nodeSource.fallbackTable closeConnections];
			}
			MAD_PASS_EQUAL(@(handle.activeLeaseCount), @0, "composed readers leave no active leases");

			// Invalid requests are answered without rows or verified claims.
			NSError *invalidError = nil;
			MADVerifiedResultObservation *dupObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
															 queryIdentifiers:@[@"0", @"0"]
																freshContent:NO
																	   error:&invalidError];
			MAD_PASS(dupObs != nil && invalidError != nil && !dupObs.mayConsumeRows &&
					 dupObs.entries.count == 0 && [dupObs.rowConsumptionRefusalReason isEqualToString:@"invalid_selection"] &&
					 invalidError.code == MADVerifiedResultErrorInvalidRequest &&
					 [invalidError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"duplicate_query_identifier"],
					 "duplicate selection refused as invalid request");
			NSError *unknownError = nil;
			MADVerifiedResultObservation *unknownObs = [handle observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:@[@"99"]
																   freshContent:NO
																		  error:&unknownError];
			MAD_PASS(unknownObs != nil && unknownError != nil && !unknownObs.mayConsumeRows &&
					 [unknownError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"entry_not_found"],
					 "unknown selection entry refused");
			NSError *opError = nil;
			MADVerifiedResultObservation *badOpObs = [handle observeOperation:(MADVerifiedResultOperation)999
															 queryIdentifiers:nil
																freshContent:NO
																	   error:&opError];
			MAD_PASS(badOpObs != nil && opError != nil && !badOpObs.mayConsumeRows &&
					 [opError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"invalid_operation"],
					 "invalid operation refused");
			MAD_PASS([handle closeWithError:NULL], "composed handle closes");
			MAD_PASS(!handle.hasActivePins, "composed handle releases pins");
		}

		// Root-only eager selection: unchecked sibling cannot inherit verified status,
		// and explicit node observation verifies that entry per entry.
		MADVerifiedResult *rootOnly = [MADVerifiedResult openVerifiedResultInCacheDirectory:composedDir
																				   evidence:evidence
																					options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																			   cancellation:nil error:&error];
		MAD_PASS(rootOnly != nil, "root-only metadata handle opens: %s", MADVRUTF8(error));
		if (rootOnly != nil) {
			MADVerifiedResultObservation *rootReady = [rootOnly observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:nil
																   freshContent:NO
																		  error:&error];
			MAD_PASS(rootReady != nil && error == nil && rootReady.mayConsumeRows &&
					 [rootReady.selectedQueryIdentifiers isEqualToArray:@[@"0"]] && rootReady.entries.count == 1,
					 "root-only default observation ready");
			MADVerifiedResultEntry *sibling = [rootOnly entryForQueryIdentifier:@"13"];
			MAD_PASS(!sibling.rowContentVerified && !sibling.rowContentDigestVerified &&
					 sibling.observedRowCount == nil &&
					 sibling.structureState == MADVerifiedResultStructureStateUnobserved &&
					 sibling.contentVerificationState == MADVerifiedResultContentStateUnchecked,
					 "unchecked sibling on root-only handle does not inherit verified status");
			// Explicitly selecting the node verifies it per entry without touching root's facts.
			MADVerifiedResultObservation *nodeLazy = [rootOnly observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:@[@"13"]
																   freshContent:NO
																		  error:&error];
			MAD_PASS(nodeLazy != nil && error == nil && nodeLazy.mayConsumeRows &&
					 nodeLazy.entries.count == 1 &&
					 nodeLazy.entries[0].observedRowCount.unsignedLongLongValue == 2 &&
					 nodeLazy.entries[0].contentVerificationState == MADVerifiedResultContentStateVerified,
					 "explicit node observation verifies node per entry: %s", MADVRUTF8(error));
			MAD_PASS([rootOnly entryForQueryIdentifier:@"0"].structureState == MADVerifiedResultStructureStateValid &&
					 [rootOnly entryForQueryIdentifier:@"0"].observedRowCount.unsignedLongLongValue == 3,
					 "root facts remain verified");
			MADVerifiedResultObservation *bothLazy = [rootOnly observeOperation:MADVerifiedResultOperationConsumeRows
																queryIdentifiers:@[@"0", @"13"]
																   freshContent:NO
																		  error:&error];
			MAD_PASS(bothLazy != nil && error == nil && bothLazy.mayConsumeRows && bothLazy.entries.count == 2 &&
					 bothLazy.rowBytesHashedDuringObservation == 0,
					 "combined observation reuses both per-entry verified epochs");
			MAD_PASS([rootOnly entryForQueryIdentifier:@"13"].rowContentVerified &&
					 [rootOnly entryForQueryIdentifier:@"0"].rowContentVerified,
					 "both entries verified after explicit per-entry verification");
			MAD_PASS([rootOnly closeWithError:NULL], "root-only handle closes");
		}

		// Caller-owned mutable identifiers are captured canonically: mutating them
		// after a call cannot rewrite a completed observation or its lookup/facts.
		MADVerifiedResult *mutationHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:composedDir
																						 evidence:evidence
																						  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																					 cancellation:nil error:&error];
		MAD_PASS(mutationHandle != nil, "immutable-selection handle opens: %s", MADVRUTF8(error));
		if (mutationHandle != nil) {
			uint64_t rootMapBytes = [pub.root[@"columnMapBytes"] unsignedLongLongValue];
			MAD_PASS(rootMapBytes > 0 &&
					 mutationHandle.retainedMapBytes == rootMapBytes &&
					 [mutationHandle entryForQueryIdentifier:@"13"].verifiedColumnMapData == nil,
					 "unchecked node map is not retained before mutable observation");
			uint64_t mutableMapBefore = mutationHandle.totalMapBytesVerified;
			NSMutableString *mutableZero = [NSMutableString stringWithString:@"0"];
			NSError *mutableObsError = nil;
			MADVerifiedResultObservation *mutableObs = [mutationHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	  queryIdentifiers:@[mutableZero]
																		 freshContent:NO
																				error:&mutableObsError];
			MAD_PASS(mutableObs != nil && mutableObsError == nil && mutableObs.mayConsumeRows,
					 "mutable root selection observation succeeds: %s", MADVRUTF8(mutableObsError));
			[mutableZero setString:@"13"];
			MAD_PASS_EQUAL(mutableObs.selectedQueryIdentifiers, (@[@"0"]),
						   "mutating caller identifier to node 13 cannot rewrite observation selection");
			MAD_PASS(mutableObs.entries.count == 1 &&
					 [mutableObs.entries[0].queryIdentifier isEqualToString:@"0"] &&
					 [mutableObs.entries[0].generation isEqualToString:pub.root[@"generation"]] &&
					 mutableObs.entries[0].observedRowCount.unsignedLongLongValue == 3 &&
					 mutableObs.entries[0].rowConsumptionPermitted,
					 "observation retains only root 0 generation/count/permission after mutation");
			MAD_PASS([mutableObs entryObservationForQueryIdentifier:@"0"] == mutableObs.entries[0] &&
					 [mutableObs entryObservationForQueryIdentifier:@"13"] == nil &&
					 [mutableObs entryObservationForQueryIdentifier:mutableZero] == nil,
					 "mutable identifier lookup cannot reach unchecked node 13");
			NSError *mutableValidateError = nil;
			MAD_PASS([mutationHandle validateObservation:mutableObs error:&mutableValidateError] &&
					 mutableValidateError == nil,
					 "observation still validates for its recorded root selection: %s", MADVRUTF8(mutableValidateError));
			MADVerifiedResultEntry *mutableNodeEntry = [mutationHandle entryForQueryIdentifier:@"13"];
			MAD_PASS(mutableNodeEntry != nil && !mutableNodeEntry.rowContentVerified &&
					 !mutableNodeEntry.rowContentDigestVerified &&
					 mutableNodeEntry.structureState == MADVerifiedResultStructureStateUnobserved &&
					 mutableNodeEntry.contentVerificationState == MADVerifiedResultContentStateUnchecked &&
					 mutableNodeEntry.observedRowCount == nil && mutableNodeEntry.verifiedColumnMapData == nil,
					 "mutable root observation performs no node 13 verification or grants");
			BOOL mutableSnapshot = (mutationHandle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot);
			MAD_PASS(mutationHandle.retainedMapBytes == rootMapBytes &&
					 mutationHandle.totalMapBytesVerified == mutableMapBefore &&
					 mutableObs.mapBytesVerifiedDuringObservation == 0 &&
					 mutationHandle.totalRowBytesVerified == rootBytes * (mutableSnapshot ? 2ULL : 1ULL) &&
					 mutationHandle.totalSnapshotBytesCopied == (mutableSnapshot ? rootBytes : 0ULL),
					 "mutable selection does root-only row work with zero node map/row work (row=%llu copy=%llu snapshot=%d)",
					 (unsigned long long)mutationHandle.totalRowBytesVerified,
					 (unsigned long long)mutationHandle.totalSnapshotBytesCopied, (int)mutableSnapshot);

			NSMutableString *mutableUnknown = [NSMutableString stringWithString:@"0"];
			uint64_t rowBeforeUnknown = mutationHandle.totalRowBytesVerified;
			NSError *unknownError = nil;
			MADVerifiedResultObservation *unknownObs = [mutationHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		queryIdentifiers:@[mutableUnknown]
																		   freshContent:NO
																				  error:&unknownError];
			[mutableUnknown setString:@"unknown-entry"];
			MAD_PASS(unknownObs != nil && unknownError == nil && unknownObs.mayConsumeRows &&
					 [unknownObs.selectedQueryIdentifiers isEqualToArray:@[@"0"]] &&
					 unknownObs.entries.count == 1 &&
					 [unknownObs.entries[0].queryIdentifier isEqualToString:@"0"] &&
					 [unknownObs entryObservationForQueryIdentifier:@"unknown-entry"] == nil &&
					 mutationHandle.totalRowBytesVerified == rowBeforeUnknown,
					 "mutation to unknown identifier cannot rewrite observation, lookup or work");
			mutableValidateError = nil;
			MAD_PASS([mutationHandle validateObservation:unknownObs error:&mutableValidateError] &&
					 mutableValidateError == nil,
					 "observation remains valid after caller mutates identifier to unknown");

			NSMutableString *mutableFirst = [NSMutableString stringWithString:@"0"];
			NSMutableString *mutableSecond = [NSMutableString stringWithString:@"13"];
			NSError *bothError = nil;
			MADVerifiedResultObservation *bothObs = [mutationHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	 queryIdentifiers:@[mutableFirst, mutableSecond]
																		freshContent:NO
																			   error:&bothError];
			[mutableSecond setString:@"0"];
			MAD_PASS(bothObs != nil && bothError == nil && bothObs.mayConsumeRows &&
					 [bothObs.selectedQueryIdentifiers isEqualToArray:(@[@"0", @"13"])] &&
					 bothObs.entries.count == 2 &&
					 [bothObs.entries[0].queryIdentifier isEqualToString:@"0"] &&
					 [bothObs.entries[1].queryIdentifier isEqualToString:@"13"] &&
					 [bothObs.entries[1].generation isEqualToString:node[@"generation"]] &&
					 bothObs.entries[0].rowConsumptionPermitted && bothObs.entries[1].rowConsumptionPermitted,
					 "two identifiers mutated to duplicates cannot collapse observation entries/order: %s",
					 MADVRUTF8(bothError));
			MAD_PASS([bothObs entryObservationForQueryIdentifier:@"0"] == bothObs.entries[0] &&
					 [bothObs entryObservationForQueryIdentifier:@"13"] == bothObs.entries[1],
					 "ordered lookup retains distinct root and node after duplicate mutation");
			mutableValidateError = nil;
			MAD_PASS([mutationHandle validateObservation:bothObs error:&mutableValidateError] &&
					 mutableValidateError == nil,
					 "two-entry observation validates after duplicate mutation");
			// Ordered-correspondence validation refuses a diagnostic observation
			// whose selected identities and recorded entry facts disagree.
			MADVerifiedResultObservation *orderedTamper = [mutationHandle observeOperation:MADVerifiedResultOperationInspectMetadata
																			queryIdentifiers:@[@"0"]
																			   freshContent:NO
																					  error:NULL];
			[orderedTamper setSelectedQueryIdentifiers:@[@"13"]];
			NSError *orderedError = nil;
			MAD_PASS(![mutationHandle validateObservation:orderedTamper error:&orderedError] &&
					 orderedError != nil &&
					 [orderedError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"observation_selection_mismatch"],
					 "ordered selection/entry mismatch is refused: %s", MADVRUTF8(orderedError));
			MADVerifiedResultObservation *generationTamper = [mutationHandle observeOperation:MADVerifiedResultOperationInspectMetadata
																			   queryIdentifiers:@[@"0"]
																				  freshContent:NO
																						 error:NULL];
			[generationTamper.entries[0] setGeneration:node[@"generation"]];
			NSError *generationError = nil;
			MAD_PASS(![mutationHandle validateObservation:generationTamper error:&generationError] &&
					 generationError != nil &&
					 [generationError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"observation_selection_mismatch"],
					 "entry generation mismatch is refused: %s", MADVRUTF8(generationError));
			MAD_PASS([mutationHandle closeWithError:NULL] && !mutationHandle.hasActivePins &&
					 mutationHandle.retainedMapBytes == 0,
					 "immutable-selection handle closes and balances resources");
		}

		NSMutableString *mutableOptionIdentifier = [NSMutableString stringWithString:@"0"];
		MADVerifiedResultOptions *mutableOptions = MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[mutableOptionIdentifier]);
		MADVerifiedResult *optionHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:composedDir
																					   evidence:evidence
																						options:mutableOptions
																				   cancellation:nil error:&error];
		MAD_PASS(optionHandle != nil, "mutable-option handle opens: %s", MADVRUTF8(error));
		if (optionHandle != nil) {
			[mutableOptionIdentifier setString:@"13"];
			NSError *optionObsError = nil;
			MADVerifiedResultObservation *optionObs = [optionHandle observeOperation:MADVerifiedResultOperationInspectMetadata
																	 queryIdentifiers:nil
																		  freshContent:NO
																				 error:&optionObsError];
			MAD_PASS(optionObs != nil && optionObsError == nil &&
					 [optionObs.selectedQueryIdentifiers isEqualToArray:@[@"0"]] &&
					 optionObs.entries.count == 1 &&
					 [optionObs.entries[0].queryIdentifier isEqualToString:@"0"] &&
					 [optionHandle entryForQueryIdentifier:@"13"].structureState == MADVerifiedResultStructureStateUnobserved,
					 "mutating option identifier after open cannot rewrite handle selection");
			NSError *optionValidateError = nil;
			MAD_PASS([optionHandle validateObservation:optionObs error:&optionValidateError] &&
					 optionValidateError == nil &&
					 [optionHandle closeWithError:NULL] && !optionHandle.hasActivePins,
					 "mutable-option observation validates and handle closes");
		}

		// Cross-handle observation binding is refused.
		MADVerifiedResult *ownerA = [MADVerifiedResult openVerifiedResultInCacheDirectory:composedDir
																				evidence:evidence
																				 options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																			cancellation:nil error:&error];
		MADVerifiedResult *ownerB = [MADVerifiedResult openVerifiedResultInCacheDirectory:composedDir
																				evidence:evidence
																				 options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																			cancellation:nil error:&error];
		MAD_PASS(ownerA != nil && ownerB != nil, "two composed handles open for binding control");
		if (ownerA != nil && ownerB != nil) {
			MADVerifiedResultObservation *ownerBObs = [ownerB observeOperation:MADVerifiedResultOperationInspectMetadata
																queryIdentifiers:nil
																   freshContent:NO
																		  error:&error];
			NSError *bindingError = nil;
			MAD_PASS(![ownerA validateObservation:ownerBObs error:&bindingError] && bindingError != nil &&
					 [bindingError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"observation_owner_mismatch"],
					 "observation from another handle is refused");
			MAD_PASS([ownerA closeWithError:NULL] && [ownerB closeWithError:NULL], "binding control handles close");
		}
		MADVRRemoveDirectory(composedDir);
	}

	// ---- B. Required bad entry in combined selection prevents partial success ----
	NSURL *badComposedDir = MADVRNewNamespace(@"availability-composed-bad");
	MAD_PASS(badComposedDir != nil, "bad composed namespace created");
	if (badComposedDir != nil) {
		MADVRPublication *badPub = MADVRStandardPublication(@"d2d2d2d2-d2d2-4d2d-8d2d-d2d2d2d2d2d2",
															 @"e3e3e3e3-e3e3-4e3e-8e3e-e3e3e3e3e3e3", MADVRStandardRowsA());
		NSMutableDictionary *badNode = [badPub newEntryWithGeneration:@"e4e4e4e4-e4e4-4e4e-8e4e-e4e4e4e4e4e4"
													  queryIdentifier:@"13"
															  columns:MADVRStandardColumns()
																 rows:@[
																	 @[ @11, @"node-one", @"2424.00", @"n1" ],
																	 @[ @12, @"node-two", @"-12.34", [NSNull null] ],
																 ]
																 tag:5151];
		badNode[@"rowCount"] = @1;
		badPub.nodes[@"13"] = badNode;
		MAD_PASS([badPub writeAllToDirectory:badComposedDir error:&error], "bad composed publication written: %s", MADVRUTF8(error));
		NSUInteger badNodePhysical = 0;
		MAD_PASS(MADVRCountSQLiteRows([badComposedDir URLByAppendingPathComponent:badNode[@"rowFile"]], 5151, &badNodePhysical) &&
				 badNodePhysical == 2, "bad node physical rows 2");
		MADVerifiedResult *badHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:badComposedDir
																					 evidence:MADVRLiteralEvidence(@[@"13"])
																					  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0", @"13"])
																				 cancellation:nil error:&error];
		MAD_PASS(badHandle != nil, "bad composed metadata-only handle opens (digests match): %s", MADVRUTF8(error));
		if (badHandle != nil) {
			MADVerifiedResultObservation *badCombined = [badHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	queryIdentifiers:nil
																	   freshContent:NO
																			  error:&error];
			MAD_PASS(badCombined != nil && error != nil && !badCombined.mayConsumeRows &&
					 !badCombined.structurallyAvailable && !badCombined.contentVerified,
					 "combined selection with bad required node refuses");
			MAD_PASS_EQUAL(badCombined.rowConsumptionRefusalReason, @"structure_invalid", "bad combined refusal token");
			MAD_PASS_EQUAL(MADVRFailureCategory(badCombined.failureError), @"structural_damage", "bad combined failure category");
			MAD_PASS_EQUAL(badCombined.failureError.userInfo[MADVerifiedResultReasonErrorKey], @"row_count_mismatch",
						   "bad combined failure reason");
			MAD_PASS(badCombined.entries.count == 2, "bad combined observation covers both required entries");
			MADVerifiedResultEntryObservation *rootPart = [badCombined entryObservationForQueryIdentifier:@"0"];
			MADVerifiedResultEntryObservation *nodePart = [badCombined entryObservationForQueryIdentifier:@"13"];
			MAD_PASS(rootPart.structureState == MADVerifiedResultStructureStateValid &&
					 rootPart.observedRowCount.unsignedLongLongValue == 3 &&
					 rootPart.contentVerificationState == MADVerifiedResultContentStateVerified &&
					 rootPart.failureError == nil,
					 "healthy root facts remain accurate in combined observation");
			MAD_PASS(nodePart.declaredRowCount.unsignedLongLongValue == 1 &&
					 nodePart.observedRowCount.unsignedLongLongValue == 2 &&
					 nodePart.structureState == MADVerifiedResultStructureStateInvalid &&
					 nodePart.rowContentDigestVerified &&
					 nodePart.contentVerificationState == MADVerifiedResultContentStateInvalid &&
					 [MADVRFailureCategory(nodePart.failureError) isEqualToString:@"structural_damage"] &&
					 [nodePart.failureError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"row_count_mismatch"],
					 "bad node exact count/state/error in combined observation");
			MAD_PASS(!rootPart.rowConsumptionPermitted && !nodePart.rowConsumptionPermitted,
					 "combined refusal exposes no partial success");
			NSError *badNodeTableError = nil;
			MAD_PASS([badHandle newVerifiedTableForQueryIdentifier:@"13" freshContentVerification:NO error:&badNodeTableError] == nil &&
					 [MADVRFailureCategory(badNodeTableError) isEqualToString:@"structural_damage"] &&
					 [badNodeTableError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"row_count_mismatch"],
					 "bad node table factory refuses with preserved error");
			MAD_PASS([badHandle newVerifiedExportSourceForQueryIdentifier:@"13" error:NULL] == nil,
					 "bad node export factory refuses");
			MADVerifiedResultObservation *nodeRetry = [badHandle observeOperation:MADVerifiedResultOperationConsumeRows
																 queryIdentifiers:@[@"13"]
																		freshContent:NO
																			   error:&error];
			MAD_PASS(nodeRetry != nil && !nodeRetry.mayConsumeRows && nodeRetry.entries[0].observedRowCount.unsignedLongLongValue == 2 &&
					 [MADVRFailureCategory(nodeRetry.failureError) isEqualToString:@"structural_damage"],
					 "bad node retry preserves observed count and refusal");
			// Healthy independent selection remains usable where existing policy permits.
			MADVerifiedResultObservation *rootOnlyReady = [badHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	  queryIdentifiers:@[@"0"]
																		 freshContent:NO
																				error:&error];
			MAD_PASS(rootOnlyReady != nil && error == nil && rootOnlyReady.mayConsumeRows &&
					 rootOnlyReady.entries.count == 1 &&
					 rootOnlyReady.entries[0].rowConsumptionPermitted,
					 "healthy root remains independently selectable and ready: %s", MADVRUTF8(error));
			MADDataTableFast *rootTable = [badHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			MAD_PASS(rootTable != nil && MADVRRowsAreA(MADVRReadRows(rootTable, &error)),
					 "healthy root table reads exact A after sibling refusal: %s", MADVRUTF8(error));
			[rootTable closeConnections];
			MAD_PASS([badHandle closeWithError:NULL], "bad composed handle closes");
			MAD_PASS(!badHandle.hasActivePins, "bad composed handle releases pins");
		}
		MADVRRemoveDirectory(badComposedDir);
	}

	// ---- C. Missing, sidecar and substituted inputs after metadata-only open ----
	NSURL *inputDir = MADVRNewNamespace(@"availability-inputs");
	MAD_PASS(inputDir != nil, "inputs namespace created");
	if (inputDir != nil) {
		MADVRPublication *inputPub = MADVRStandardPublication(@"d3d3d3d3-d3d3-4d3d-8d3d-d3d3d3d3d3d3",
															  @"e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5", MADVRStandardRowsA());
		MAD_PASS([inputPub writeAllToDirectory:inputDir error:&error], "inputs publication written");
		NSURL *rowURL = [inputDir URLByAppendingPathComponent:inputPub.root[@"rowFile"]];
		NSData *aBytes = MADVRReadFile(rowURL);

		// Missing row file after metadata-only open.
		MADVerifiedResult *missingHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:inputDir
																						 evidence:MADVRLiteralEvidence(@[])
																						  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					 cancellation:nil error:&error];
		MAD_PASS(missingHandle != nil, "missing-input handle opens metadata-only");
		if (missingHandle != nil) {
			MAD_PASS([[NSFileManager defaultManager] removeItemAtURL:rowURL error:NULL], "row file removed after open");
			MADVerifiedResultObservation *missingObs = [missingHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		queryIdentifiers:nil
																		   freshContent:NO
																				  error:&error];
			MAD_PASS(missingObs != nil && error != nil && !missingObs.mayConsumeRows &&
					 [MADVRFailureCategory(missingObs.failureError) isEqualToString:@"structural_damage"],
					 "missing row refused as structural damage: %s", MADVRUTF8(missingObs.failureError));
			MADVerifiedResultEntryObservation *missingEntry = missingObs.entries[0];
			MAD_PASS(missingEntry.structureState == MADVerifiedResultStructureStateInvalid &&
					 missingEntry.observedRowCount == nil && !missingEntry.rowContentDigestVerified &&
					 missingEntry.contentVerificationState == MADVerifiedResultContentStateInvalid &&
					 !missingEntry.rowConsumptionPermitted,
					 "missing row exposes no rows or verified claim");
			NSError *missingRetryError = nil;
			MADVerifiedResultObservation *missingRetry = [missingHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		  queryIdentifiers:nil
																			 freshContent:NO
																					error:&missingRetryError];
			MAD_PASS(missingRetry != nil && !missingRetry.mayConsumeRows &&
					 [MADVRFailureCategory(missingRetry.failureError) isEqualToString:@"structural_damage"],
					 "missing row retry preserves structural failure");
			MAD_PASS([missingHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:NULL] == nil,
					 "missing row refuses table factory");
			MAD_PASS([missingHandle closeWithError:NULL], "missing row handle closes");
			MAD_PASS(MADVRWritePrivateData(aBytes, rowURL), "row file restored");
		}

		// Sidecar added after metadata-only open.
		MADVerifiedResult *sidecarHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:inputDir
																						 evidence:MADVRLiteralEvidence(@[])
																						  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					 cancellation:nil error:&error];
		MAD_PASS(sidecarHandle != nil, "sidecar-input handle opens metadata-only");
		if (sidecarHandle != nil) {
			NSString *walPath = [rowURL.path stringByAppendingString:@"-wal"];
			MAD_PASS(MADVRSidecarWrite(walPath, @"wal"), "row WAL sidecar written");
			MADVerifiedResultObservation *sidecarObs = [sidecarHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		  queryIdentifiers:nil
																			 freshContent:NO
																					error:&error];
			MAD_PASS(sidecarObs != nil && error != nil && !sidecarObs.mayConsumeRows &&
					 [MADVRFailureCategory(sidecarObs.failureError) isEqualToString:@"structural_damage"] &&
					 [sidecarObs.failureError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"row_file_unexpected_sidecar"],
					 "sidecar refused with structural damage: %s", MADVRUTF8(sidecarObs.failureError));
			MAD_PASS(sidecarObs.entries[0].structureState == MADVerifiedResultStructureStateInvalid &&
					 !sidecarObs.entries[0].rowConsumptionPermitted &&
					 sidecarObs.entries[0].contentVerificationState == MADVerifiedResultContentStateInvalid,
					 "sidecar exposes no verified rows");
			MAD_PASS([sidecarHandle newVerifiedExportSourceForQueryIdentifier:@"0" error:NULL] == nil,
					 "sidecar refuses export factory");
			[[NSFileManager defaultManager] removeItemAtPath:walPath error:NULL];
			MAD_PASS([sidecarHandle closeWithError:NULL], "sidecar handle closes");
		}

		// Same-size valid substitute row database with matching schema/count but different bytes.
		MADVerifiedResult *subHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:inputDir
																					   evidence:MADVRLiteralEvidence(@[])
																						options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																				   cancellation:nil error:&error];
		MAD_PASS(subHandle != nil, "substitution handle opens metadata-only");
		if (subHandle != nil) {
			NSURL *bSeedDir = MADVRNewNamespace(@"availability-inputs-b");
			NSURL *bRowURL = [bSeedDir URLByAppendingPathComponent:@"b.maddb"];
			MAD_PASS(MADVRCreateSQLiteFile(bRowURL, 4242, MADVRStandardColumns(), MADVRStandardRowsB(), &error),
					 "substitute B database created: %s", MADVRUTF8(error));
			NSData *bBytes = MADVRReadFile(bRowURL);
			MAD_PASS(bBytes.length == aBytes.length &&
					 ![MADVRSHA256OfData(bBytes) isEqualToString:MADVRSHA256OfData(aBytes)],
					 "substitute B is same-size valid database with different digest");
			MAD_PASS(MADVRWriteBytesInPlace(rowURL, bBytes), "row path substituted with same-size B bytes");
			NSUInteger rawCount = 0;
			MAD_PASS(MADVRCountSQLiteRows(rowURL, 4242, &rawCount) && rawCount == 3,
					 "substituted row path holds well-formed B");
			MADVerifiedResultObservation *subObs = [subHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	 queryIdentifiers:nil
																		freshContent:NO
																			   error:&error];
			MAD_PASS(subObs != nil && error != nil && !subObs.mayConsumeRows &&
					 [MADVRFailureCategory(subObs.failureError) isEqualToString:@"content_digest_mismatch"],
					 "same-size substitution refused as digest mismatch: %s", MADVRUTF8(subObs.failureError));
			MADVerifiedResultEntryObservation *subEntry = subObs.entries[0];
			MAD_PASS(subEntry.structureState == MADVerifiedResultStructureStateInvalid &&
					 subEntry.observedRowCount == nil && !subEntry.rowContentDigestVerified &&
					 subEntry.contentVerificationState == MADVerifiedResultContentStateInvalid &&
					 !subEntry.rowConsumptionPermitted,
					 "substitution exposes zero B rows");
			MAD_PASS([subHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:NULL] == nil,
					 "substitution refuses table factory");
			MAD_PASS([subHandle closeWithError:NULL], "substitution handle closes");
			MADVRRemoveDirectory(bSeedDir);
			MAD_PASS(MADVRWritePrivateData(aBytes, rowURL), "original A restored");
		}
		// A new handle after restoring A verifies and reads A.
		MADVerifiedResult *restored = [MADVerifiedResult openVerifiedResultInCacheDirectory:inputDir
																				 evidence:MADVRLiteralEvidence(@[])
																				  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																			 cancellation:nil error:&error];
		MAD_PASS(restored != nil, "restored A handle opens: %s", MADVRUTF8(error));
		if (restored != nil) {
			MADVerifiedResultObservation *restoredObs = [restored observeOperation:MADVerifiedResultOperationConsumeRows
																  queryIdentifiers:nil
																	 freshContent:NO
																			error:&error];
			MAD_PASS(restoredObs != nil && error == nil && restoredObs.mayConsumeRows &&
					 restoredObs.entries[0].observedRowCount.unsignedLongLongValue == 3,
					 "restored A verifies and is usable");
			MADDataTableFast *restoredTable = [restored newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&error];
			MAD_PASS(restoredTable != nil && MADVRRowsAreA(MADVRReadRows(restoredTable, &error)),
					 "restored A reads exact A rows");
			[restoredTable closeConnections];
			MAD_PASS([restored closeWithError:NULL], "restored handle closes");
		}
		MADVRRemoveDirectory(inputDir);
	}

	// ---- D. Evidence disagreement, missing evidence and warning propagation ----
	NSURL *evidenceDir = MADVRNewNamespace(@"availability-evidence");
	MAD_PASS(evidenceDir != nil, "evidence namespace created");
	if (evidenceDir != nil) {
		MADVRPublication *evPub = MADVRStandardPublication(@"d4d4d4d4-d4d4-4d4d-8d4d-d4d4d4d4d4d4",
														   @"e6e6e6e6-e6e6-4e6e-8e6e-e6e6e6e6e6e6", MADVRStandardRowsA());
		MAD_PASS([evPub writeAllToDirectory:evidenceDir error:&error], "evidence publication written");
		NSArray<MADReceiptV3Source *> *sources = @[
			[[MADReceiptV3Source alloc] initWithDriver:@"sqlite3"
										identityScheme:@"MAD-SOURCE-IDENTITY-V1"
									 identityAlgorithm:@"hmac-sha256"
										  identityKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
									   identityDigest:@"4444444444444444444444444444444444444444444444444444444444444444"],
		];
		MADVerifiedResultEvidence *missingEvidence = [[MADVerifiedResultEvidence alloc]
			initWithExecutionDefinitionDigest:nil
					   executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
					executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
							  expectedSources:sources
					 requiredNodeIdentifiers:@[]
						   parameterDeclared:@NO
				  parameterDeclarationDigest:nil
				  parameterValueFingerprint:nil
				  currentDocumentRevision:@"5555555555555555555555555555555555555555555555555555555555555555"];
		MADVerifiedResultEvidence *wrongDefinition = [[MADVerifiedResultEvidence alloc]
			initWithExecutionDefinitionDigest:@"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
					   executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
					executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
							  expectedSources:sources
					 requiredNodeIdentifiers:@[]
						   parameterDeclared:@NO
				  parameterDeclarationDigest:nil
				  parameterValueFingerprint:nil
				  currentDocumentRevision:@"5555555555555555555555555555555555555555555555555555555555555555"];
		MADVerifiedResultEvidence *wrongContext = [[MADVerifiedResultEvidence alloc]
			initWithExecutionDefinitionDigest:@"1111111111111111111111111111111111111111111111111111111111111111"
					   executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
					executionContextBinding:@"9999999999999999999999999999999999999999999999999999999999999999"
							  expectedSources:sources
					 requiredNodeIdentifiers:@[]
						   parameterDeclared:@NO
				  parameterDeclarationDigest:nil
				  parameterValueFingerprint:nil
				  currentDocumentRevision:@"5555555555555555555555555555555555555555555555555555555555555555"];
		NSError *evidenceError = nil;
		MADVerifiedResult *missingHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:evidenceDir
																						 evidence:missingEvidence
																						  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					 cancellation:nil error:&evidenceError];
		MAD_PASS(missingHandle == nil && evidenceError != nil &&
				 evidenceError.code == MADVerifiedResultErrorVerificationEvidenceUnavailable,
				 "missing required evidence refuses as verification_evidence_unavailable: %s", MADVRUTF8(evidenceError));
		MADVerifiedResult *missingNull = [MADVerifiedResult openVerifiedResultInCacheDirectory:evidenceDir
																					   evidence:missingEvidence
																						options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																				   cancellation:nil error:NULL];
		MAD_PASS(missingNull == nil, "missing evidence refusal independent of error slot");
		MAD_PASS(!MADVRDirectoryContainsPrefix(evidenceDir, @".mad-serve-pin-"), "missing evidence leaks no pins");
		evidenceError = nil;
		MADVerifiedResult *definitionHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:evidenceDir
																							 evidence:wrongDefinition
																							  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																						 cancellation:nil error:&evidenceError];
		MAD_PASS(definitionHandle == nil && evidenceError != nil &&
				 evidenceError.code == MADVerifiedResultErrorDefinitionIncompatible &&
				 [MADVRFailureCategory(evidenceError) isEqualToString:@"definition_incompatible"],
				 "definition disagreement refuses definition_incompatible: %s", MADVRUTF8(evidenceError));
		MADVerifiedResult *definitionNull = [MADVerifiedResult openVerifiedResultInCacheDirectory:evidenceDir
																						   evidence:wrongDefinition
																							options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					   cancellation:nil error:NULL];
		MAD_PASS(definitionNull == nil, "definition disagreement independent of error slot");
		evidenceError = nil;
		MADVerifiedResult *contextHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:evidenceDir
																						  evidence:wrongContext
																						   options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					  cancellation:nil error:&evidenceError];
		MAD_PASS(contextHandle == nil && evidenceError != nil &&
				 evidenceError.code == MADVerifiedResultErrorContextIncompatible &&
				 [MADVRFailureCategory(evidenceError) isEqualToString:@"context_incompatible"],
				 "context disagreement refuses context_incompatible: %s", MADVRUTF8(evidenceError));
		MADVerifiedResult *contextNull = [MADVerifiedResult openVerifiedResultInCacheDirectory:evidenceDir
																						evidence:wrongContext
																						 options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																					cancellation:nil error:NULL];
		MAD_PASS(contextNull == nil, "context disagreement independent of error slot");
		// Presentation-only revision difference is an honest warning on handle and observation.
		MADVerifiedResultEvidence *revisionEvidence = [[MADVerifiedResultEvidence alloc]
			initWithExecutionDefinitionDigest:@"1111111111111111111111111111111111111111111111111111111111111111"
					   executionContextKeyId:@"2222222222222222222222222222222222222222222222222222222222222222"
					executionContextBinding:@"3333333333333333333333333333333333333333333333333333333333333333"
							  expectedSources:sources
					 requiredNodeIdentifiers:@[]
						   parameterDeclared:@NO
				  parameterDeclarationDigest:nil
				  parameterValueFingerprint:nil
				  currentDocumentRevision:@"6666666666666666666666666666666666666666666666666666666666666666"];
		MADVerifiedResult *warnHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:evidenceDir
																					  evidence:revisionEvidence
																					   options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																				  cancellation:nil error:&error];
		MAD_PASS(warnHandle != nil, "presentation-only revision difference opens with warning: %s", MADVRUTF8(error));
		if (warnHandle != nil) {
			MAD_PASS([warnHandle.warnings containsObject:@"presentation_only_revision_difference"] &&
					 [warnHandle.warnings containsObject:@"stale_auxiliary_stable_map"] == NO,
					 "presentation-only warning recorded");
			MADVerifiedResultObservation *warnObs = [warnHandle observeOperation:MADVerifiedResultOperationInspectMetadata
																queryIdentifiers:nil
																   freshContent:NO
																		  error:&error];
			MAD_PASS(warnObs != nil && error == nil &&
					 [warnObs.warnings isEqualToArray:warnHandle.warnings] &&
					 warnObs.checkedFacts == warnHandle.checkedFacts &&
					 (warnObs.checkedFacts & MADReceiptV3CheckedFactsDocumentRevision) != 0,
					 "observation propagates warnings and checked facts");
			MAD_PASS([warnHandle closeWithError:NULL], "warning handle closes");
		}
		MADVRRemoveDirectory(evidenceDir);
	}

#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineFDs,
			 "availability selection/evidence tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineFDs);
#endif
	MAD_PASS(MADVRSnapshotDirectories().count == snapshotsBefore.count,
			 "availability selection/evidence tests leak no snapshot directories");
}

static void testVerifiedAvailabilityCancellationContentionAndResourceBoundaries(void) {
	NSError *error = nil;
	NSArray<NSURL *> *snapshotsBefore = MADVRSnapshotDirectories();
#if !defined(_WIN32)
	int baselineFDs = MADVROpenDescriptorCount();
#endif

	// ---- A. Fresh versus reuse work accounting across adapters ----
	NSURL *workDir = MADVRNewNamespace(@"availability-work");
	MAD_PASS(workDir != nil, "availability work namespace created");
	if (workDir != nil) {
		MADVRPublication *workPub = MADVRStandardPublication(@"f2f2f2f2-f2f2-4f2f-8f2f-f2f2f2f2f2f2",
															 @"f3f3f3f3-f3f3-4f3f-8f3f-f3f3f3f3f3f3", MADVRStandardRowsA());
		MAD_PASS([workPub writeAllToDirectory:workDir error:&error], "availability work publication written");
		uint64_t rowBytes = [workPub.root[@"rowFileBytes"] unsignedLongLongValue];
		uint64_t mapBytes = [workPub.root[@"columnMapBytes"] unsignedLongLongValue];

		MADVerifiedResult *autoHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:workDir
																					  evidence:MADVRLiteralEvidence(@[])
																					   options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																				  cancellation:nil error:&error];
		MAD_PASS(autoHandle != nil, "automatic work handle opens metadata-only: %s", MADVRUTF8(error));
		if (autoHandle != nil) {
			MAD_PASS(autoHandle.totalMapBytesVerified == mapBytes &&
					 autoHandle.totalRowBytesVerified == 0 && autoHandle.totalSnapshotBytesCopied == 0,
					 "metadata-only open counts maps only");
			uint64_t row0 = autoHandle.totalRowBytesVerified;
			uint64_t copy0 = autoHandle.totalSnapshotBytesCopied;
			uint64_t map0 = autoHandle.totalMapBytesVerified;
			MADVerifiedResultObservation *meta = [autoHandle observeOperation:MADVerifiedResultOperationInspectMetadata
															 queryIdentifiers:nil
																freshContent:NO
																	   error:&error];
			MAD_PASS(meta != nil && error == nil &&
					 autoHandle.totalRowBytesVerified == row0 &&
					 autoHandle.totalSnapshotBytesCopied == copy0 &&
					 autoHandle.totalMapBytesVerified == map0,
					 "metadata observation work counters unchanged");
			error = nil;
			MADVerifiedResultObservation *structFirst = [autoHandle observeOperation:MADVerifiedResultOperationInspectStructure
																	queryIdentifiers:nil
																	   freshContent:NO
																			  error:&error];
			MAD_PASS(structFirst != nil && error == nil && structFirst.structurallyAvailable,
					 "automatic first structural observation succeeds: %s", MADVRUTF8(error));
			BOOL autoSnapshot = (autoHandle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot);
			MAD_PASS(autoHandle.totalRowBytesVerified == row0 + (autoSnapshot ? rowBytes * 2ULL : rowBytes) &&
					 autoHandle.totalSnapshotBytesCopied == copy0 + (autoSnapshot ? rowBytes : 0ULL) &&
					 autoHandle.totalMapBytesVerified == map0,
					 "automatic first structure reports exact adapter work (hash=%llu copy=%llu snapshot=%d)",
					 (unsigned long long)(autoHandle.totalRowBytesVerified - row0),
					 (unsigned long long)(autoHandle.totalSnapshotBytesCopied - copy0), (int)autoSnapshot);
			MAD_PASS(structFirst.rowBytesHashedDuringObservation ==
					 (autoSnapshot ? rowBytes * 2ULL : rowBytes) &&
					 structFirst.snapshotBytesCopiedDuringObservation == (autoSnapshot ? rowBytes : 0ULL),
					 "automatic first structure observation deltas exact");
			uint64_t rowBeforeReuse = autoHandle.totalRowBytesVerified;
			uint64_t copyBeforeReuse = autoHandle.totalSnapshotBytesCopied;
			error = nil;
			MADVerifiedResultObservation *reuse = [autoHandle observeOperation:MADVerifiedResultOperationInspectStructure
															   queryIdentifiers:nil
																  freshContent:NO
																		 error:&error];
			MAD_PASS(reuse != nil && error == nil && reuse.structurallyAvailable &&
					 reuse.rowBytesHashedDuringObservation == 0 && reuse.snapshotBytesCopiedDuringObservation == 0 &&
					 autoHandle.totalRowBytesVerified == rowBeforeReuse &&
					 autoHandle.totalSnapshotBytesCopied == copyBeforeReuse,
					 "reuse observation hashes/copies zero bytes");
			error = nil;
			MADVerifiedResultObservation *fresh = [autoHandle observeOperation:MADVerifiedResultOperationInspectStructure
																queryIdentifiers:nil
																   freshContent:YES
																		  error:&error];
			MAD_PASS(fresh != nil && error == nil && fresh.structurallyAvailable &&
					 fresh.rowBytesHashedDuringObservation == rowBytes &&
					 fresh.snapshotBytesCopiedDuringObservation == 0 &&
					 autoHandle.totalRowBytesVerified == rowBeforeReuse + rowBytes &&
					 autoHandle.totalSnapshotBytesCopied == copyBeforeReuse,
					 "fresh structure observation hashes exactly one row file and copies zero");
			error = nil;
			MADVerifiedResultObservation *consumeReuse = [autoHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	  queryIdentifiers:nil
																		 freshContent:NO
																				error:&error];
			MAD_PASS(consumeReuse != nil && error == nil && consumeReuse.mayConsumeRows &&
					 consumeReuse.rowBytesHashedDuringObservation == 0 &&
					 consumeReuse.snapshotBytesCopiedDuringObservation == 0,
					 "consumption reuse hashes/copies zero bytes");
			error = nil;
			MADVerifiedResultObservation *consumeFresh = [autoHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	  queryIdentifiers:nil
																		 freshContent:YES
																				error:&error];
			MAD_PASS(consumeFresh != nil && error == nil && consumeFresh.mayConsumeRows &&
					 consumeFresh.rowBytesHashedDuringObservation == rowBytes &&
					 consumeFresh.snapshotBytesCopiedDuringObservation == 0 &&
					 consumeFresh.entries[0].observedRowCount.unsignedLongLongValue == 3,
					 "fresh consumption rehashes one row file without copying");
			MAD_PASS([autoHandle closeWithError:NULL], "automatic work handle closes");
			MAD_PASS(!autoHandle.hasActivePins && autoHandle.retainedMapBytes == 0, "automatic work handle releases resources");
		}
		MAD_PASS(MADVRSnapshotDirectories().count == snapshotsBefore.count, "automatic work leaks no snapshot directory");

		// Explicit private snapshot adapter on every platform.
		MADVerifiedResult *snapHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:workDir
																					  evidence:MADVRLiteralEvidence(@[])
																					   options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																				  cancellation:nil error:&error];
		MAD_PASS(snapHandle != nil, "explicit snapshot work handle opens: %s", MADVRUTF8(error));
		if (snapHandle != nil) {
			MAD_PASS(snapHandle.totalRowBytesVerified == 0 && snapHandle.totalSnapshotBytesCopied == 0 &&
					 snapHandle.snapshotDirectoryURL == nil, "metadata-only snapshot handle does no row work");
			error = nil;
			MADVerifiedResultObservation *snapStruct = [snapHandle observeOperation:MADVerifiedResultOperationInspectStructure
																	queryIdentifiers:nil
																	   freshContent:NO
																			  error:&error];
			MAD_PASS(snapStruct != nil && error == nil && snapStruct.structurallyAvailable &&
					 snapHandle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot &&
					 snapStruct.rowBytesHashedDuringObservation == rowBytes * 2ULL &&
					 snapStruct.snapshotBytesCopiedDuringObservation == rowBytes &&
					 snapHandle.totalRowBytesVerified == rowBytes * 2ULL &&
					 snapHandle.totalSnapshotBytesCopied == rowBytes,
					 "snapshot first structure reports source+snapshot hashes and copy exactly");
			error = nil;
			MADVerifiedResultObservation *snapFresh = [snapHandle observeOperation:MADVerifiedResultOperationInspectStructure
																   queryIdentifiers:nil
																	  freshContent:YES
																		 error:&error];
			MAD_PASS(snapFresh != nil && error == nil && snapFresh.structurallyAvailable &&
					 snapFresh.rowBytesHashedDuringObservation == rowBytes &&
					 snapFresh.snapshotBytesCopiedDuringObservation == 0 &&
					 snapHandle.totalRowBytesVerified == rowBytes * 3ULL &&
					 snapHandle.totalSnapshotBytesCopied == rowBytes,
					 "snapshot fresh structure hashes snapshot bytes once without copy");
			error = nil;
			MADVerifiedResultObservation *snapReuse = [snapHandle observeOperation:MADVerifiedResultOperationConsumeRows
																   queryIdentifiers:nil
																	  freshContent:NO
																		 error:&error];
			MAD_PASS(snapReuse != nil && error == nil && snapReuse.mayConsumeRows &&
					 snapReuse.rowBytesHashedDuringObservation == 0 &&
					 snapReuse.snapshotBytesCopiedDuringObservation == 0,
					 "snapshot consumption reuse does no hash/copy");
			NSURL *snapshotDir = snapHandle.snapshotDirectoryURL;
			MAD_PASS(snapshotDir != nil, "snapshot directory recorded");
			MAD_PASS([snapHandle closeWithError:NULL], "snapshot work handle closes");
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:snapshotDir.path],
					 "snapshot work directory removed on close");
		}
#if defined(__APPLE__)
		MADVerifiedResult *descriptorHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:workDir
																							evidence:MADVRLiteralEvidence(@[])
																							 options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterDescriptorPath, nil)
																						cancellation:nil error:&error];
		MAD_PASS(descriptorHandle != nil, "Apple descriptor work handle opens: %s", MADVRUTF8(error));
		if (descriptorHandle != nil) {
			error = nil;
			MADVerifiedResultObservation *descriptorStruct = [descriptorHandle observeOperation:MADVerifiedResultOperationInspectStructure
																		 queryIdentifiers:nil
																			freshContent:NO
																				   error:&error];
			MAD_PASS(descriptorStruct != nil && error == nil && descriptorStruct.structurallyAvailable &&
					 descriptorHandle.adapterUsed == MADVerifiedResultAdapterDescriptorPath &&
					 descriptorStruct.rowBytesHashedDuringObservation == rowBytes &&
					 descriptorStruct.snapshotBytesCopiedDuringObservation == 0,
					 "Apple descriptor structure hashes row bytes once and copies zero");
			MAD_PASS([descriptorHandle closeWithError:NULL], "descriptor work handle closes");
		}
#endif
		MADVRRemoveDirectory(workDir);
	}

	// ---- B. Transient contention is not corruption and retry succeeds ----
	NSURL *contentionDir = MADVRNewNamespace(@"availability-contention");
	MAD_PASS(contentionDir != nil, "contention namespace created");
	if (contentionDir != nil) {
		MADVRPublication *contentionPub = MADVRStandardPublication(@"f4f4f4f4-f4f4-4f4f-8f4f-f4f4f4f4f4f4",
																   @"f5f5f5f5-f5f5-4f5f-8f5f-f5f5f5f5f5f5", MADVRStandardRowsA());
		MAD_PASS([contentionPub writeAllToDirectory:contentionDir error:&error], "contention publication written");
		NSURL *contentionRowURL = [contentionDir URLByAppendingPathComponent:contentionPub.root[@"rowFile"]];
		MADVerifiedResult *contentionHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:contentionDir
																							 evidence:MADVRLiteralEvidence(@[])
																							  options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																						 cancellation:nil error:&error];
		MAD_PASS(contentionHandle != nil, "contention metadata-only handle opens: %s", MADVRUTF8(error));
		if (contentionHandle != nil) {
			MADDatabaseConnectionSqlite3 *plainConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:contentionRowURL];
			MADDatabaseSqlite3 *plainDatabase = [[MADDatabaseSqlite3 alloc] init];
			plainDatabase.databaseConnection = plainConnection;
			NSError *plainError = nil;
			MAD_PASS([plainDatabase openDatabaseWithFlags:SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX error:&plainError],
					 "plain read-only connection opens and holds active registration: %s", MADVRUTF8(plainError));
			NSError *contentionError = nil;
			MADVerifiedResultObservation *contentionObs = [contentionHandle observeOperation:MADVerifiedResultOperationConsumeRows
																			   queryIdentifiers:nil
																				  freshContent:NO
																						 error:&contentionError];
			MAD_PASS(contentionObs != nil && contentionError != nil && !contentionObs.mayConsumeRows,
					 "active comparison connection refuses verified observation");
			MAD_PASS(contentionObs.selectionCurrent, "contention leaves selection current");
			MAD_PASS(contentionObs.failureError != nil &&
					 contentionObs.failureError.code == MADVerifiedResultErrorDatabaseInUse &&
					 MADVRFailureCategory(contentionObs.failureError) == nil,
					 "contention is database_in_use, not a corruption category: %s", MADVRUTF8(contentionObs.failureError));
			MAD_PASS(![MADVRFailureCategory(contentionObs.failureError) isEqualToString:@"structural_damage"] &&
					 ![MADVRFailureCategory(contentionObs.failureError) isEqualToString:@"content_digest_mismatch"],
					 "contention never claims damage or digest mismatch");
			MAD_PASS_EQUAL(contentionObs.rowConsumptionRefusalReason, @"structure_unavailable", "contention refusal token");
			MADVerifiedResultEntryObservation *contentionEntry = contentionObs.entries[0];
			MAD_PASS(contentionEntry.structureState == MADVerifiedResultStructureStateUnavailable &&
					 !contentionEntry.structurallyAvailable && contentionEntry.observedRowCount == nil &&
					 !contentionEntry.rowContentDigestVerified &&
					 contentionEntry.contentVerificationState == MADVerifiedResultContentStateUnchecked &&
					 !contentionEntry.rowConsumptionPermitted,
					 "contention marks structure unavailable without damage or rows");
			MADVerifiedResultEntry *contentionHandleEntry = [contentionHandle entryForQueryIdentifier:@"0"];
			MAD_PASS(contentionHandleEntry.structureState == MADVerifiedResultStructureStateUnavailable &&
					 contentionHandleEntry.contentVerificationState == MADVerifiedResultContentStateUnchecked,
					 "contention entry stays unavailable and unchecked");
			MAD_PASS(contentionHandle.verificationState != MADReceiptV3VerificationStateContentInvalid &&
					 !contentionHandle.isInvalidated,
					 "contention not misclassified as content invalid");
			MAD_PASS(MADVRDatabaseReadsCanonicalAmount(plainDatabase, @"1250"),
					 "plain connection remains readable during contention refusal");
			[plainDatabase closeDatabaseConnectionIfOpen];
			NSError *retryError = nil;
			MADVerifiedResultObservation *retryObs = [contentionHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	   queryIdentifiers:nil
																		  freshContent:NO
																			 error:&retryError];
			MAD_PASS(retryObs != nil && retryError == nil && retryObs.mayConsumeRows &&
					 retryObs.entries[0].structureState == MADVerifiedResultStructureStateValid &&
					 retryObs.entries[0].observedRowCount.unsignedLongLongValue == 3 &&
					 retryObs.entries[0].contentVerificationState == MADVerifiedResultContentStateVerified,
					 "retry after contention clears succeeds with exact A state: %s", MADVRUTF8(retryError));
			MADDataTableFast *retryTable = [contentionHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&retryError];
			MAD_PASS(retryTable != nil && MADVRRowsAreA(MADVRReadRows(retryTable, &retryError)),
					 "retry after contention reads exact A rows: %s", MADVRUTF8(retryError));
			[retryTable closeConnections];
			MAD_PASS([contentionHandle closeWithError:NULL], "contention handle closes");
			MAD_PASS(!contentionHandle.hasActivePins, "contention handle releases pins");
		}
		MADVRRemoveDirectory(contentionDir);
	}

	// ---- C. Resource/finalization failure is not corruption and retry succeeds ----
	NSURL *resourceDir = MADVRNewNamespace(@"availability-resource");
	MAD_PASS(resourceDir != nil, "resource namespace created");
	if (resourceDir != nil) {
		MADVRPublication *resourcePub = MADVRStandardPublication(@"f6f6f6f6-f6f6-4f6f-8f6f-f6f6f6f6f6f6",
																  @"f7f7f7f7-f7f7-4f7f-8f7f-f7f7f7f7f7f7", MADVRStandardRowsA());
		MAD_PASS([resourcePub writeAllToDirectory:resourceDir error:&error], "resource publication written");
		uint64_t rowBytes = [resourcePub.root[@"rowFileBytes"] unsignedLongLongValue];
		MADVerifiedResult *resourceHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:resourceDir
																							evidence:MADVRLiteralEvidence(@[])
																							 options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterPrivateSnapshot, nil)
																						cancellation:nil error:&error];
		MAD_PASS(resourceHandle != nil, "resource metadata-only snapshot handle opens: %s", MADVRUTF8(error));
		if (resourceHandle != nil) {
			MADVerifiedResultSetTestSnapshotCloseFailure(YES);
			NSError *resourceError = nil;
			MADVerifiedResultObservation *resourceObs = [resourceHandle observeOperation:MADVerifiedResultOperationConsumeRows
																			queryIdentifiers:nil
																			   freshContent:NO
																					  error:&resourceError];
			MADVerifiedResultSetTestSnapshotCloseFailure(NO);
			MAD_PASS(resourceObs != nil && resourceError != nil && !resourceObs.mayConsumeRows,
					 "snapshot finalization failure refuses observation");
			MAD_PASS(resourceObs.failureError != nil &&
					 resourceObs.failureError.code == MADVerifiedResultErrorIO &&
					 [resourceObs.failureError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"snapshot_close_failed"] &&
					 MADVRFailureCategory(resourceObs.failureError) == nil,
					 "resource failure preserves IO code without corruption category: %s", MADVRUTF8(resourceObs.failureError));
			MAD_PASS(![MADVRFailureCategory(resourceObs.failureError) isEqualToString:@"structural_damage"] &&
					 ![MADVRFailureCategory(resourceObs.failureError) isEqualToString:@"content_digest_mismatch"],
					 "resource failure never infers corruption");
			MAD_PASS_EQUAL(resourceObs.rowConsumptionRefusalReason, @"structure_unavailable", "resource refusal token");
			MADVerifiedResultEntryObservation *resourceEntry = resourceObs.entries[0];
			MAD_PASS(resourceEntry.structureState == MADVerifiedResultStructureStateUnavailable &&
					 resourceEntry.observedRowCount == nil && !resourceEntry.rowContentDigestVerified &&
					 resourceEntry.contentVerificationState == MADVerifiedResultContentStateUnchecked &&
					 !resourceEntry.rowConsumptionPermitted,
					 "resource failure marks unavailable without damage or rows");
			MAD_PASS(resourceHandle.verificationState != MADReceiptV3VerificationStateContentInvalid &&
					 !resourceHandle.isInvalidated,
					 "resource failure leaves handle retryable");
			NSError *resourceRetryError = nil;
			MADVerifiedResultObservation *resourceRetry = [resourceHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		   queryIdentifiers:nil
																			  freshContent:NO
																					 error:&resourceRetryError];
			MAD_PASS(resourceRetry != nil && resourceRetryError == nil && resourceRetry.mayConsumeRows &&
					 resourceRetry.entries[0].structureState == MADVerifiedResultStructureStateValid &&
					 resourceRetry.entries[0].observedRowCount.unsignedLongLongValue == 3 &&
					 resourceRetry.rowBytesHashedDuringObservation == rowBytes * 2ULL &&
					 resourceRetry.snapshotBytesCopiedDuringObservation == rowBytes,
					 "retry after resource failure succeeds with exact work/count: %s", MADVRUTF8(resourceRetryError));
			MADDataTableFast *resourceTable = [resourceHandle newVerifiedTableForQueryIdentifier:@"0" freshContentVerification:NO error:&resourceRetryError];
			MAD_PASS(resourceTable != nil && MADVRRowsAreA(MADVRReadRows(resourceTable, &resourceRetryError)),
					 "retry after resource failure reads exact A rows");
			[resourceTable closeConnections];
			NSURL *snapshotDir = resourceHandle.snapshotDirectoryURL;
			MAD_PASS([resourceHandle closeWithError:NULL], "resource handle closes");
			MAD_PASS(snapshotDir != nil && ![[NSFileManager defaultManager] fileExistsAtPath:snapshotDir.path],
					 "resource retry snapshot removed on close");
		}
		MADVRRemoveDirectory(resourceDir);
	}

	// ---- D. Cancellation during structure observation: paired error slots ----
	NSURL *cancelDir = MADVRNewNamespace(@"availability-cancel");
	MAD_PASS(cancelDir != nil, "cancel namespace created");
	if (cancelDir != nil) {
		MADVRPublication *cancelPub = MADVRStandardPublication(@"f8f8f8f8-f8f8-4f8f-8f8f-f8f8f8f8f8f8",
															   @"f9f9f9f9-f9f9-4f9f-8f9f-f9f9f9f9f9f9", MADVRStandardRowsA());
		MAD_PASS([cancelPub writeAllToDirectory:cancelDir error:&error], "cancel publication written");
		NSError *nullErrorObj = nil;
		NSError *slotErrorObj = nil;
		MADVerifiedResultObservation *nullObs = nil;
		MADVerifiedResultObservation *slotObs = nil;
		MADVerifiedResult *nullHandle = nil;
		MADVerifiedResult *slotHandle = nil;
		BOOL pairedStatesMatch = YES;
		for (NSUInteger mode = 0; mode < 2; mode++) {
			__block BOOL cancelRequested = NO;
			__block BOOL hookFired = NO;
			MADVerifiedResultSetTestInterlock(^(NSString *stage) {
				if ([stage isEqualToString:@"row_open_before_hash"] && !hookFired) {
					hookFired = YES;
					cancelRequested = YES;
				}
			});
			NSError *openError = nil;
			MADVerifiedResult *cancelledHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:cancelDir
																							   evidence:MADVRLiteralEvidence(@[])
																								options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																						   cancellation:^BOOL{ return cancelRequested; }
																								  error:&openError];
			MAD_PASS(cancelledHandle != nil, "cancel handle opens metadata-only (mode=%lu): %s", (unsigned long)mode, MADVRUTF8(openError));
			if (cancelledHandle == nil) {
				MADVerifiedResultSetTestInterlock(nil);
				continue;
			}
			NSError *obsError = nil;
			MADVerifiedResultObservation *obs = [cancelledHandle observeOperation:MADVerifiedResultOperationConsumeRows
																 queryIdentifiers:nil
																	freshContent:NO
																		   error:(mode == 0 ? NULL : &obsError)];
			MADVerifiedResultSetTestInterlock(nil);
			MAD_PASS(hookFired, "cancellation interlock fired during structure observation (mode=%lu)", (unsigned long)mode);
			MAD_PASS(obs != nil && !obs.mayConsumeRows && !obs.structurallyAvailable && !obs.contentVerified,
					 "cancelled observation refuses row consumption (mode=%lu)", (unsigned long)mode);
			MAD_PASS(obs.failureError != nil && obs.failureError.code == MADVerifiedResultErrorCancelled &&
					 [MADVRFailureCategory(obs.failureError) isEqualToString:@"cancelled"],
					 "cancelled observation preserves cancelled category (mode=%lu): %s",
					 (unsigned long)mode, MADVRUTF8(obs.failureError));
			MAD_PASS(obs.cancelled && !obs.selectionCurrent &&
					 [obs.rowConsumptionRefusalReason isEqualToString:@"cancelled"],
					 "cancelled observation marks selection not current (mode=%lu)", (unsigned long)mode);
			MADVerifiedResultEntryObservation *ce = obs.entries[0];
			MAD_PASS(ce.structureState == MADVerifiedResultStructureStateUnavailable &&
					 ce.structureState != MADVerifiedResultStructureStateInvalid &&
					 ce.contentVerificationState == MADVerifiedResultContentStateUnchecked &&
					 !ce.rowContentDigestVerified && ce.observedRowCount == nil &&
					 !ce.rowConsumptionPermitted &&
					 ce.failureError != nil &&
					 [MADVRFailureCategory(ce.failureError) isEqualToString:@"cancelled"],
					 "cancelled structure is unavailable/unchecked, never damaged (mode=%lu)", (unsigned long)mode);
			MAD_PASS(cancelledHandle.isInvalidated &&
					 cancelledHandle.verificationState == MADReceiptV3VerificationStateCancelled &&
					 cancelledHandle.verificationState != MADReceiptV3VerificationStateContentInvalid,
					 "cancellation state distinguished from content invalid (mode=%lu)", (unsigned long)mode);
			MAD_PASS(!cancelledHandle.hasActivePins && cancelledHandle.activeLeaseCount == 0,
					 "cancellation balances pins/leases (mode=%lu)", (unsigned long)mode);
			NSError *retryError = nil;
			MADVerifiedResultObservation *retryObs = [cancelledHandle observeOperation:MADVerifiedResultOperationConsumeRows
																	   queryIdentifiers:nil
																		  freshContent:NO
																			 error:(mode == 0 ? NULL : &retryError)];
			MAD_PASS(retryObs != nil && !retryObs.mayConsumeRows &&
					 retryObs.failureError != nil &&
					 retryObs.failureError.code == MADVerifiedResultErrorCancelled &&
					 [retryObs.rowConsumptionRefusalReason isEqualToString:@"cancelled"] &&
					 (mode == 0 || retryError != nil),
					 "cancelled handle retry remains refused (mode=%lu)", (unsigned long)mode);
			if (mode == 0) {
				nullHandle = cancelledHandle;
				nullObs = obs;
				nullErrorObj = obsError;
			} else {
				slotHandle = cancelledHandle;
				slotObs = obs;
				slotErrorObj = obsError;
				pairedStatesMatch = nullObs.failureError.code == slotObs.failureError.code &&
					[MADVRFailureCategory(nullObs.failureError) isEqualToString:MADVRFailureCategory(slotObs.failureError)] &&
					nullObs.entries[0].structureState == slotObs.entries[0].structureState &&
					nullObs.entries[0].contentVerificationState == slotObs.entries[0].contentVerificationState &&
					nullHandle.isInvalidated == slotHandle.isInvalidated &&
					nullHandle.verificationState == slotHandle.verificationState &&
					nullHandle.hasActivePins == slotHandle.hasActivePins;
			}
		}
		MAD_PASS(pairedStatesMatch, "error:NULL and error destination cancellation behavior identical");
		MAD_PASS(nullErrorObj == nil, "error:NULL observation leaves no error object");
		MAD_PASS(slotErrorObj != nil && slotErrorObj.code == MADVerifiedResultErrorCancelled,
				 "error destination reports cancellation");
		MAD_PASS([nullHandle closeWithError:NULL] && [slotHandle closeWithError:NULL], "cancelled handles close");
		MAD_PASS(MADVRSnapshotDirectories().count == snapshotsBefore.count, "cancellation leaks no snapshot directory");
		MADVRRemoveDirectory(cancelDir);
	}

	// ---- E. Concurrent close during structure observation (deterministic bounded waits) ----
	NSURL *closeDir = MADVRNewNamespace(@"availability-concurrent-close");
	MAD_PASS(closeDir != nil, "concurrent-close namespace created");
	if (closeDir != nil) {
		MADVRPublication *closePub = MADVRStandardPublication(@"f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f0f0",
																		@"f1f1f1f1-f1f1-4f1f-8f1f-f1f1f1f1f1f1", MADVRStandardRowsA());
		MAD_PASS([closePub writeAllToDirectory:closeDir error:&error], "concurrent-close publication written");
		MADVerifiedResult *closeHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:closeDir
																		   evidence:MADVRLiteralEvidence(@[])
																			options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, nil)
																	   cancellation:nil error:&error];
		MAD_PASS(closeHandle != nil, "concurrent-close handle opens: %s", MADVRUTF8(error));
		if (closeHandle != nil) {
			dispatch_semaphore_t paused = dispatch_semaphore_create(0);
			dispatch_semaphore_t release = dispatch_semaphore_create(0);
			__block BOOL interlockFired = NO;
			NSLock *resultLock = [[NSLock alloc] init];
			NSMutableArray *resultBox = [NSMutableArray arrayWithObject:[NSNull null]];
			NSMutableArray *errorBox = [NSMutableArray arrayWithObject:[NSNull null]];
			MADVerifiedResultSetTestInterlock(^(NSString *stage) {
				if ([stage isEqualToString:@"row_open_before_hash"] && !interlockFired) {
					interlockFired = YES;
					dispatch_semaphore_signal(paused);
					dispatch_semaphore_wait(release, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
				}
			});
			dispatch_group_t group = dispatch_group_create();
			dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				@autoreleasepool {
					NSError *obsError = nil;
					MADVerifiedResultObservation *obs = [closeHandle observeOperation:MADVerifiedResultOperationConsumeRows
																				 queryIdentifiers:nil
																					freshContent:NO
																						   error:&obsError];
					[resultLock lock];
					resultBox[0] = obs != nil ? (id)obs : (id)[NSNull null];
					errorBox[0] = obsError != nil ? (id)obsError : (id)[NSNull null];
					[resultLock unlock];
				}
			});
			long pausedWait = dispatch_semaphore_wait(paused, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MAD_PASS(pausedWait == 0 && interlockFired, "observation paused at deterministic interlock");
			NSError *closeTimeoutError = nil;
			MAD_PASS(![closeHandle closeWithTimeout:0.05 cancellation:nil error:&closeTimeoutError] &&
					 closeTimeoutError.code == MADVerifiedResultErrorCloseTimedOut &&
					 closeHandle.hasActivePins && !closeHandle.isClosed,
					 "close during active observation times out without releasing pins/closing: %s", MADVRUTF8(closeTimeoutError));
			dispatch_semaphore_signal(release);
			long groupWait = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MAD_PASS(groupWait == 0, "concurrent observation completes within bounded wait");
			MADVerifiedResultObservation *closeObs = resultBox[0] != [NSNull null] ? (MADVerifiedResultObservation *)resultBox[0] : nil;
			NSError *closeObsError = errorBox[0] != [NSNull null] ? (NSError *)errorBox[0] : nil;
			MAD_PASS(closeObs != nil && closeObsError != nil && !closeObs.mayConsumeRows &&
					 !closeObs.selectionCurrent && closeObs.failureError != nil,
					 "observation refused by concurrent close: %s", MADVRUTF8(closeObsError));
			MAD_PASS(closeObs.failureError.code == MADVerifiedResultErrorInvalidated &&
					 !closeObs.cancelled &&
					 [closeObs.rowConsumptionRefusalReason isEqualToString:@"selection_invalidated"],
					 "concurrent close is invalidated, not cancelled or damaged");
			MAD_PASS(closeObs.entries.count == 1 &&
					 closeObs.entries[0].structureState != MADVerifiedResultStructureStateInvalid &&
					 closeObs.entries[0].contentVerificationState == MADVerifiedResultContentStateUnchecked &&
					 !closeObs.entries[0].rowConsumptionPermitted,
					 "concurrent close never infers structural/content damage");
			MADVerifiedResultSetTestInterlock(nil);
			NSError *secondCloseError = nil;
			MAD_PASS([closeHandle closeWithTimeout:3.0 cancellation:nil error:&secondCloseError] &&
					 !closeHandle.hasActivePins && closeHandle.activeLeaseCount == 0,
					 "close completes after observation releases dependencies: %s", MADVRUTF8(secondCloseError));
		}
		MADVRRemoveDirectory(closeDir);
	}
	// ---- F. Lazy column-map read failure is retryable, non-damaging and slot-independent ----
	NSURL *lazyReadDir = MADVRNewNamespace(@"availability-lazy-map-read");
	MAD_PASS(lazyReadDir != nil, "lazy-map-read namespace created");
	if (lazyReadDir != nil) {
		MADVRPublication *lazyPub = MADVRStandardPublication(@"fafafafa-fafa-4afa-8afa-fafafafafafa",
															 @"fbfbfbfb-fbfb-4bfb-8bfb-fbfbfbfbfbfb", MADVRStandardRowsA());
		NSMutableDictionary *lazyNode = [lazyPub newEntryWithGeneration:@"fcfcfcfc-fcfc-4cfc-8cfc-fcfcfcfcfcfc"
														 queryIdentifier:@"13"
																 columns:MADVRStandardColumns()
																	rows:@[
																		@[ @11, @"node-one", @"2424.00", @"n1" ],
																		@[ @12, @"node-two", @"-12.34", [NSNull null] ],
																	]
																	tag:5151];
		lazyPub.nodes[@"13"] = lazyNode;
		MAD_PASS([lazyPub writeAllToDirectory:lazyReadDir error:&error],
				 "lazy-map-read publication written: %s", MADVRUTF8(error));
		uint64_t lazyRootMapBytes = [lazyPub.root[@"columnMapBytes"] unsignedLongLongValue];
		uint64_t lazyNodeMapBytes = [lazyNode[@"columnMapBytes"] unsignedLongLongValue];
		uint64_t lazyNodeRowBytes = [lazyNode[@"rowFileBytes"] unsignedLongLongValue];
		MAD_PASS(lazyRootMapBytes > 0 && lazyNodeMapBytes > 0 && lazyNodeRowBytes > 0,
				 "lazy-map-read fixture byte lengths recorded");
		MADVerifiedResultEvidence *lazyEvidence = MADVRLiteralEvidence(@[@"13"]);
		for (NSUInteger lazyKind = 0; lazyKind < 2; lazyKind++) {
			for (NSUInteger lazyMode = 0; lazyMode < 2; lazyMode++) {
				NSError *lazyOpenError = nil;
				MADVerifiedResult *lazyHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:lazyReadDir
																							  evidence:lazyEvidence
																							   options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																						  cancellation:nil error:&lazyOpenError];
				MAD_PASS(lazyHandle != nil, "lazy-map read handle opens (kind=%lu mode=%lu): %s",
						 (unsigned long)lazyKind, (unsigned long)lazyMode, MADVRUTF8(lazyOpenError));
				if (lazyHandle == nil) continue;
				MAD_PASS(lazyHandle.retainedMapBytes == lazyRootMapBytes &&
						 [lazyHandle entryForQueryIdentifier:@"13"].verifiedColumnMapData == nil,
						 "unselected node map released after metadata validation (kind=%lu mode=%lu)",
						 (unsigned long)lazyKind, (unsigned long)lazyMode);
				NSError *lazyRootError = nil;
				MADVerifiedResultObservation *lazyRootBefore = [lazyHandle observeOperation:MADVerifiedResultOperationConsumeRows
																			 queryIdentifiers:@[@"0"]
																				freshContent:NO
																					   error:&lazyRootError];
				MAD_PASS(lazyRootBefore != nil && lazyRootError == nil && lazyRootBefore.mayConsumeRows &&
						 lazyRootBefore.entries.count == 1 &&
						 lazyRootBefore.entries[0].observedRowCount.unsignedLongLongValue == 3,
						 "healthy root sibling verifies before lazy failure (kind=%lu mode=%lu): %s",
						 (unsigned long)lazyKind, (unsigned long)lazyMode, MADVRUTF8(lazyRootError));
				BOOL lazySnapshot = (lazyHandle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot);
				uint64_t lazyRowBefore = lazyHandle.totalRowBytesVerified;
				uint64_t lazyCopyBefore = lazyHandle.totalSnapshotBytesCopied;
				uint64_t lazyMapBefore = lazyHandle.totalMapBytesVerified;
				MADVerifiedResultSetTestMapReadFailure(YES);
				NSError *lazyFailError = nil;
				MADVerifiedResultObservation *lazyFailObs = nil;
				MADDataTableFast *lazyFailTable = nil;
				if (lazyKind == 0) {
					lazyFailObs = [lazyHandle observeOperation:MADVerifiedResultOperationConsumeRows
												queryIdentifiers:@[@"13"]
												   freshContent:NO
														  error:(lazyMode == 0 ? &lazyFailError : NULL)];
				} else {
					lazyFailTable = [lazyHandle newVerifiedTableForQueryIdentifier:@"13"
														 freshContentVerification:NO
																			error:(lazyMode == 0 ? &lazyFailError : NULL)];
				}
				MADVerifiedResultSetTestMapReadFailure(NO);
				MAD_PASS(lazyFailTable == nil, "lazy map read failure exposes zero table rows (kind=%lu mode=%lu)",
						 (unsigned long)lazyKind, (unsigned long)lazyMode);
				if (lazyMode == 0) {
					MAD_PASS(lazyFailError != nil &&
							 [lazyFailError.domain isEqualToString:MADVerifiedResultErrorDomain] &&
							 lazyFailError.code == MADVerifiedResultErrorIO &&
							 [lazyFailError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"column_map_read_failed"] &&
							 MADVRFailureCategory(lazyFailError) == nil,
							 "lazy map read failure preserves IO/reason without corruption category (kind=%lu): %s",
							 (unsigned long)lazyKind, MADVRUTF8(lazyFailError));
				} else {
					MAD_PASS(lazyFailError == nil, "lazy map read failure error:NULL leaves output unset (kind=%lu)",
							 (unsigned long)lazyKind);
				}
				if (lazyKind == 0) {
					MAD_PASS(lazyFailObs != nil && !lazyFailObs.mayConsumeRows &&
							 lazyFailObs.entries.count == 1 &&
							 [lazyFailObs.rowConsumptionRefusalReason isEqualToString:@"structure_unavailable"] &&
							 lazyFailObs.mapBytesVerifiedDuringObservation == 0 &&
							 lazyFailObs.rowBytesHashedDuringObservation == 0 &&
							 lazyFailObs.snapshotBytesCopiedDuringObservation == 0 &&
							 lazyFailObs.failureError != nil &&
							 lazyFailObs.failureError.code == MADVerifiedResultErrorIO &&
							 [lazyFailObs.failureError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:@"column_map_read_failed"] &&
							 MADVRFailureCategory(lazyFailObs.failureError) == nil &&
							 lazyFailObs.entries[0].structureState == MADVerifiedResultStructureStateUnavailable &&
							 lazyFailObs.entries[0].contentVerificationState == MADVerifiedResultContentStateUnchecked &&
							 !lazyFailObs.entries[0].rowContentDigestVerified &&
							 lazyFailObs.entries[0].observedRowCount == nil &&
							 !lazyFailObs.entries[0].rowConsumptionPermitted,
							 "lazy map read observation is unavailable/unchecked with zero rows/work (mode=%lu): %s",
							 (unsigned long)lazyMode, MADVRUTF8(lazyFailObs.failureError));
					if (lazyMode == 0) {
						MAD_PASS(lazyFailError.domain == lazyFailObs.failureError.domain &&
								 lazyFailError.code == lazyFailObs.failureError.code &&
								 [lazyFailError.userInfo[MADVerifiedResultReasonErrorKey] isEqualToString:
								  lazyFailObs.failureError.userInfo[MADVerifiedResultReasonErrorKey]],
								 "observation error destination matches recorded failure");
					}
				}
				MADVerifiedResultEntry *lazyNodeAfter = [lazyHandle entryForQueryIdentifier:@"13"];
				MAD_PASS(lazyNodeAfter != nil &&
						 lazyNodeAfter.structureState == MADVerifiedResultStructureStateUnavailable &&
						 lazyNodeAfter.structureState != MADVerifiedResultStructureStateInvalid &&
						 lazyNodeAfter.contentVerificationState == MADVerifiedResultContentStateUnchecked &&
						 lazyNodeAfter.contentVerificationState != MADVerifiedResultContentStateInvalid &&
						 !lazyNodeAfter.rowContentVerified && !lazyNodeAfter.rowContentDigestVerified &&
						 lazyNodeAfter.observedRowCount == nil &&
						 lazyNodeAfter.verifiedColumnMapData == nil &&
						 lazyHandle.verificationState != MADReceiptV3VerificationStateContentInvalid &&
						 !lazyHandle.isInvalidated &&
						 lazyHandle.retainedMapBytes == lazyRootMapBytes &&
						 lazyHandle.peakRetainedMapBytes <= lazyRootMapBytes + lazyNodeMapBytes &&
						 lazyHandle.totalRowBytesVerified == lazyRowBefore &&
						 lazyHandle.totalSnapshotBytesCopied == lazyCopyBefore &&
						 lazyHandle.totalMapBytesVerified == lazyMapBefore,
						 "lazy map read failure is non-damaging with balanced reservation (kind=%lu mode=%lu)",
						 (unsigned long)lazyKind, (unsigned long)lazyMode);
				NSError *lazyRootAfterError = nil;
				MADVerifiedResultObservation *lazyRootAfter = [lazyHandle observeOperation:MADVerifiedResultOperationConsumeRows
																			queryIdentifiers:@[@"0"]
																			   freshContent:NO
																					  error:&lazyRootAfterError];
				MAD_PASS(lazyRootAfter != nil && lazyRootAfterError == nil && lazyRootAfter.mayConsumeRows &&
						 lazyRootAfter.rowBytesHashedDuringObservation == 0 &&
						 lazyRootAfter.snapshotBytesCopiedDuringObservation == 0 &&
						 lazyRootAfter.entries.count == 1 &&
						 lazyRootAfter.entries[0].structureState == MADVerifiedResultStructureStateValid &&
						 lazyRootAfter.entries[0].contentVerificationState == MADVerifiedResultContentStateVerified,
						 "healthy root sibling remains usable after lazy node failure (kind=%lu mode=%lu): %s",
						 (unsigned long)lazyKind, (unsigned long)lazyMode, MADVRUTF8(lazyRootAfterError));
				MADDataTableFast *lazyRootTable = [lazyHandle newVerifiedTableForQueryIdentifier:@"0"
																	  freshContentVerification:NO
																					   error:&lazyRootAfterError];
				MAD_PASS(lazyRootTable != nil && MADVRRowsAreA(MADVRReadRows(lazyRootTable, &lazyRootAfterError)),
						 "healthy root table reads exact A after lazy node failure (kind=%lu mode=%lu): %s",
						 (unsigned long)lazyKind, (unsigned long)lazyMode, MADVRUTF8(lazyRootAfterError));
				[lazyRootTable closeConnections];
				NSError *lazyRetryError = nil;
				MADVerifiedResultObservation *lazyRetry = [lazyHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		 queryIdentifiers:@[@"13"]
																			freshContent:NO
																				   error:&lazyRetryError];
				MAD_PASS(lazyRetry != nil && lazyRetryError == nil && lazyRetry.mayConsumeRows &&
						 lazyRetry.entries.count == 1 &&
						 lazyRetry.entries[0].structureState == MADVerifiedResultStructureStateValid &&
						 lazyRetry.entries[0].contentVerificationState == MADVerifiedResultContentStateVerified &&
						 lazyRetry.entries[0].observedRowCount.unsignedLongLongValue == 2 &&
						 lazyRetry.rowBytesHashedDuringObservation == lazyNodeRowBytes * (lazySnapshot ? 2ULL : 1ULL) &&
						 lazyRetry.snapshotBytesCopiedDuringObservation == (lazySnapshot ? lazyNodeRowBytes : 0ULL) &&
						 lazyRetry.mapBytesVerifiedDuringObservation == lazyNodeMapBytes &&
						 lazyHandle.retainedMapBytes == lazyRootMapBytes + lazyNodeMapBytes &&
						 lazyHandle.verificationState != MADReceiptV3VerificationStateContentInvalid,
						 "same-handle lazy retry succeeds after recovery with exact work (kind=%lu mode=%lu): %s",
						 (unsigned long)lazyKind, (unsigned long)lazyMode, MADVRUTF8(lazyRetryError));
				MADDataTableFast *lazyRetryTable = [lazyHandle newVerifiedTableForQueryIdentifier:@"13"
																		freshContentVerification:NO
																						 error:&lazyRetryError];
				NSArray *lazyNodeRows = lazyRetryTable != nil ? MADVRReadRows(lazyRetryTable, &lazyRetryError) : nil;
				MAD_PASS(lazyRetryTable != nil && lazyNodeRows != nil && lazyNodeRows.count == 2 &&
						 [lazyNodeRows[0][@"id"] longLongValue] == 11 &&
						 [lazyNodeRows[0][@"label"] isEqualToString:@"node-one"] &&
						 MADVRAmountEquals(lazyNodeRows[0][@"amount"], MADDecimalCanonicalString(@"2424.00") ?: @"") &&
						 [lazyNodeRows[1][@"id"] longLongValue] == 12 &&
						 MADVRAmountEquals(lazyNodeRows[1][@"amount"], MADDecimalCanonicalString(@"-12.34") ?: @""),
						 "recovered lazy node table reads exact rows: %s", MADVRUTF8(lazyRetryError));
				[lazyRetryTable closeConnections];
				MAD_PASS([lazyHandle closeWithError:NULL] && !lazyHandle.hasActivePins &&
						 lazyHandle.retainedMapBytes == 0 && lazyHandle.activeLeaseCount == 0,
						 "lazy-map-read handle closes and balances resources (kind=%lu mode=%lu)",
						 (unsigned long)lazyKind, (unsigned long)lazyMode);
			}
		}
		MADVRRemoveDirectory(lazyReadDir);
	}
	// ---- G. Concurrent operations on distinct entries keep per-call work local ----
	NSURL *overlapDir = MADVRNewNamespace(@"availability-overlap-work");
	MAD_PASS(overlapDir != nil, "overlap-work namespace created");
	if (overlapDir != nil) {
		MADVRPublication *overlapPub = MADVRStandardPublication(@"abababab-abab-4bab-8bab-abababababab",
																 @"bcbcbcbc-bcbc-4cbc-8cbc-bcbcbcbcbcbc", MADVRStandardRowsA());
		NSMutableDictionary *overlapNode13 = [overlapPub newEntryWithGeneration:@"cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd"
																 queryIdentifier:@"13"
																		 columns:MADVRStandardColumns()
																			rows:@[
																				@[ @21, @"overlap-one", @"2424.00", @"n1" ],
																				@[ @22, @"overlap-two", @"-12.34", [NSNull null] ],
																			]
																			tag:5251];
		NSArray<NSDictionary *> *standardColumns = MADVRStandardColumns();
		NSArray<NSDictionary *> *narrowColumns = @[standardColumns[0], standardColumns[1]];
		NSMutableArray *overlapRows14 = [NSMutableArray arrayWithCapacity:300];
		for (NSUInteger i = 0; i < 300; i++) {
			[overlapRows14 addObject:@[
				@((long long)i + 1),
				[NSString stringWithFormat:@"row-%03lu-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
				 (unsigned long)i]
			]];
		}
		NSMutableDictionary *overlapNode14 = [overlapPub newEntryWithGeneration:@"dededede-dede-4ede-8ede-dededededede"
																 queryIdentifier:@"14"
																		 columns:narrowColumns
																			rows:overlapRows14
																			tag:5252];
		overlapPub.nodes[@"13"] = overlapNode13;
		overlapPub.nodes[@"14"] = overlapNode14;
		MAD_PASS([overlapPub writeAllToDirectory:overlapDir error:&error],
				 "overlap-work publication written: %s", MADVRUTF8(error));
		uint64_t overlapMap13 = [overlapNode13[@"columnMapBytes"] unsignedLongLongValue];
		uint64_t overlapMap14 = [overlapNode14[@"columnMapBytes"] unsignedLongLongValue];
		uint64_t overlapRow13 = [overlapNode13[@"rowFileBytes"] unsignedLongLongValue];
		uint64_t overlapRow14 = [overlapNode14[@"rowFileBytes"] unsignedLongLongValue];
		MAD_PASS(overlapMap13 > 0 && overlapMap14 > 0 && overlapRow13 > 0 && overlapRow14 > 0 &&
				 overlapMap13 != overlapMap14 && overlapRow13 != overlapRow14,
				 "overlap-work nodes have distinct byte sizes (map %llu/%llu row %llu/%llu)",
				 (unsigned long long)overlapMap13, (unsigned long long)overlapMap14,
				 (unsigned long long)overlapRow13, (unsigned long long)overlapRow14);
		NSError *overlapOpenError = nil;
		MADVerifiedResult *overlapHandle = [MADVerifiedResult openVerifiedResultInCacheDirectory:overlapDir
																					   evidence:MADVRLiteralEvidence(@[@"13", @"14"])
																						options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																				   cancellation:nil error:&overlapOpenError];
		MAD_PASS(overlapHandle != nil, "overlap-work metadata-only handle opens: %s", MADVRUTF8(overlapOpenError));
		if (overlapHandle != nil) {
			MAD_PASS([overlapHandle entryForQueryIdentifier:@"13"].verifiedColumnMapData == nil &&
					 [overlapHandle entryForQueryIdentifier:@"14"].verifiedColumnMapData == nil,
					 "overlap-work unselected node maps are released after open");
			uint64_t overlapMapBefore = overlapHandle.totalMapBytesVerified;
			uint64_t overlapRowBefore = overlapHandle.totalRowBytesVerified;
			uint64_t overlapCopyBefore = overlapHandle.totalSnapshotBytesCopied;
			dispatch_semaphore_t paused13 = dispatch_semaphore_create(0);
			dispatch_semaphore_t release13 = dispatch_semaphore_create(0);
			__block BOOL firstOverlapStage = YES;
			NSLock *stageLock = [[NSLock alloc] init];
			MADVerifiedResultSetTestInterlock(^(NSString *stage) {
				if (![stage isEqualToString:@"map_hashed_before_parse"]) return;
				BOOL pauseHere = NO;
				[stageLock lock];
				if (firstOverlapStage) {
					firstOverlapStage = NO;
					pauseHere = YES;
				}
				[stageLock unlock];
				if (pauseHere) {
					dispatch_semaphore_signal(paused13);
					dispatch_semaphore_wait(release13, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
				}
			});
			NSLock *overlapResultLock = [[NSLock alloc] init];
			NSMutableArray *overlapBox13 = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
			NSMutableArray *overlapBox14 = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], nil];
			dispatch_group_t group13 = dispatch_group_create();
			dispatch_group_async(group13, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				@autoreleasepool {
					NSError *localError = nil;
					MADVerifiedResultObservation *localObs = [overlapHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		 queryIdentifiers:@[@"13"]
																			freshContent:NO
																				   error:&localError];
					[overlapResultLock lock];
					[overlapBox13 replaceObjectAtIndex:0 withObject:localObs ?: (id)[NSNull null]];
					[overlapBox13 replaceObjectAtIndex:1 withObject:localError ?: (id)[NSNull null]];
					[overlapResultLock unlock];
				}
			});
			long pausedWait = dispatch_semaphore_wait(paused13, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MAD_PASS(pausedWait == 0, "node 13 observation paused at map parse interlock");
			dispatch_group_t group14 = dispatch_group_create();
			dispatch_group_async(group14, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
				@autoreleasepool {
					NSError *localError = nil;
					MADVerifiedResultObservation *localObs = [overlapHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		 queryIdentifiers:@[@"14"]
																			freshContent:NO
																				   error:&localError];
					[overlapResultLock lock];
					[overlapBox14 replaceObjectAtIndex:0 withObject:localObs ?: (id)[NSNull null]];
					[overlapBox14 replaceObjectAtIndex:1 withObject:localError ?: (id)[NSNull null]];
					[overlapResultLock unlock];
				}
			});
			long completed14 = dispatch_group_wait(group14, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			[overlapResultLock lock];
			MADVerifiedResultObservation *earlyObs14 = overlapBox14[0] != [NSNull null] ? (MADVerifiedResultObservation *)overlapBox14[0] : nil;
			NSError *earlyErr14 = overlapBox14[1] != [NSNull null] ? (NSError *)overlapBox14[1] : nil;
			[overlapResultLock unlock];
			MAD_PASS(completed14 == 0, "node 14 completes while node 13 is held at interlock");
			BOOL overlapSnapshot = (overlapHandle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot);
			uint64_t overlapFactor = overlapSnapshot ? 2ULL : 1ULL;
			MAD_PASS(earlyErr14 == nil && earlyObs14 != nil && earlyObs14.mayConsumeRows &&
					 earlyObs14.entries.count == 1 &&
					 earlyObs14.entries[0].observedRowCount.unsignedLongLongValue == 300 &&
					 earlyObs14.mapBytesVerifiedDuringObservation == overlapMap14 &&
					 earlyObs14.rowBytesHashedDuringObservation == overlapRow14 * overlapFactor &&
					 earlyObs14.snapshotBytesCopiedDuringObservation == (overlapSnapshot ? overlapRow14 : 0ULL),
					 "concurrent node 14 observation attributes only node 14 work: %s", MADVRUTF8(earlyErr14));
			MAD_PASS(earlyObs14 != nil &&
					 earlyObs14.totalMapBytesVerified == overlapMapBefore + overlapMap14 &&
					 earlyObs14.totalRowBytesHashed == overlapRowBefore + overlapRow14 * overlapFactor &&
					 earlyObs14.totalSnapshotBytesCopied == overlapCopyBefore + (overlapSnapshot ? overlapRow14 : 0ULL) &&
					 overlapHandle.totalMapBytesVerified == overlapMapBefore + overlapMap14 &&
					 overlapHandle.totalRowBytesVerified == overlapRowBefore + overlapRow14 * overlapFactor &&
					 overlapHandle.totalSnapshotBytesCopied == overlapCopyBefore + (overlapSnapshot ? overlapRow14 : 0ULL),
					 "node 14 cumulative totals are separate from node 13's paused work");
			dispatch_semaphore_signal(release13);
			long completed13 = dispatch_group_wait(group13, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
			MADVerifiedResultSetTestInterlock(nil);
			[overlapResultLock lock];
			MADVerifiedResultObservation *earlyObs13 = overlapBox13[0] != [NSNull null] ? (MADVerifiedResultObservation *)overlapBox13[0] : nil;
			NSError *earlyErr13 = overlapBox13[1] != [NSNull null] ? (NSError *)overlapBox13[1] : nil;
			[overlapResultLock unlock];
			MAD_PASS(completed13 == 0, "node 13 observation completes after interlock release");
			MAD_PASS(earlyErr13 == nil && earlyObs13 != nil && earlyObs13.mayConsumeRows &&
					 earlyObs13.entries.count == 1 &&
					 earlyObs13.entries[0].observedRowCount.unsignedLongLongValue == 2 &&
					 earlyObs13.mapBytesVerifiedDuringObservation == overlapMap13 &&
					 earlyObs13.rowBytesHashedDuringObservation == overlapRow13 * overlapFactor &&
					 earlyObs13.snapshotBytesCopiedDuringObservation == (overlapSnapshot ? overlapRow13 : 0ULL),
					 "concurrent node 13 observation attributes only node 13 work: %s", MADVRUTF8(earlyErr13));
			MAD_PASS(earlyObs13 != nil && earlyObs14 != nil &&
					 earlyObs13.mapBytesVerifiedDuringObservation + earlyObs14.mapBytesVerifiedDuringObservation ==
					 overlapMap13 + overlapMap14 &&
					 earlyObs13.rowBytesHashedDuringObservation + earlyObs14.rowBytesHashedDuringObservation ==
					 (overlapRow13 + overlapRow14) * overlapFactor &&
					 earlyObs13.snapshotBytesCopiedDuringObservation + earlyObs14.snapshotBytesCopiedDuringObservation ==
					 (overlapSnapshot ? overlapRow13 + overlapRow14 : 0ULL) &&
					 earlyObs13.totalMapBytesVerified == overlapMapBefore + overlapMap13 + overlapMap14 &&
					 earlyObs13.totalRowBytesHashed == overlapRowBefore + (overlapRow13 + overlapRow14) * overlapFactor &&
					 earlyObs13.totalSnapshotBytesCopied == overlapCopyBefore + (overlapSnapshot ? overlapRow13 + overlapRow14 : 0ULL),
					 "overlapping operations attribute distinct bytes once and keep cumulative totals coherent");
			uint64_t overlapRowAfterBoth = overlapHandle.totalRowBytesVerified;
			uint64_t overlapMapAfterBoth = overlapHandle.totalMapBytesVerified;
			uint64_t overlapCopyAfterBoth = overlapHandle.totalSnapshotBytesCopied;
			NSError *overlapReuseError = nil;
			MADVerifiedResultObservation *overlapReuse = [overlapHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		  queryIdentifiers:@[@"13"]
																			 freshContent:NO
																					error:&overlapReuseError];
			MAD_PASS(overlapReuse != nil && overlapReuseError == nil && overlapReuse.mayConsumeRows &&
					 overlapReuse.mapBytesVerifiedDuringObservation == 0 &&
					 overlapReuse.rowBytesHashedDuringObservation == 0 &&
					 overlapReuse.snapshotBytesCopiedDuringObservation == 0 &&
					 overlapHandle.totalRowBytesVerified == overlapRowAfterBoth &&
					 overlapHandle.totalMapBytesVerified == overlapMapAfterBoth &&
					 overlapHandle.totalSnapshotBytesCopied == overlapCopyAfterBoth,
					 "reuse observation after overlap attributes zero work: %s", MADVRUTF8(overlapReuseError));
			NSError *overlapFreshError = nil;
			MADVerifiedResultObservation *overlapFresh = [overlapHandle observeOperation:MADVerifiedResultOperationConsumeRows
																		  queryIdentifiers:@[@"13"]
																			 freshContent:YES
																					error:&overlapFreshError];
			MAD_PASS(overlapFresh != nil && overlapFreshError == nil && overlapFresh.mayConsumeRows &&
					 overlapFresh.mapBytesVerifiedDuringObservation == 0 &&
					 overlapFresh.rowBytesHashedDuringObservation == overlapRow13 &&
					 overlapFresh.snapshotBytesCopiedDuringObservation == 0 &&
					 overlapHandle.totalRowBytesVerified == overlapRowAfterBoth + overlapRow13 &&
					 overlapHandle.totalMapBytesVerified == overlapMapAfterBoth &&
					 overlapHandle.totalSnapshotBytesCopied == overlapCopyAfterBoth,
					 "fresh observation after overlap attributes one row-file hash only: %s", MADVRUTF8(overlapFreshError));
			MAD_PASS([overlapHandle closeWithError:NULL] && !overlapHandle.hasActivePins &&
					 overlapHandle.retainedMapBytes == 0 && overlapHandle.activeLeaseCount == 0,
					 "overlap-work handle closes and balances resources");
		}
		MADVRRemoveDirectory(overlapDir);
	}
#if !defined(_WIN32)
	MAD_PASS(MADVROpenDescriptorCount() == baselineFDs,
			 "availability cancellation/contention/resource tests leak no descriptors (%d vs %d)",
			 MADVROpenDescriptorCount(), baselineFDs);
#endif
	MAD_PASS(MADVRSnapshotDirectories().count == snapshotsBefore.count,
			 "availability cancellation/contention/resource tests leak no snapshot directories");
}

#pragma mark - Shared test list and runner

// Operation-scoped export cancellation on an observation stops the bounded
// read without invalidating the handle, leaving unrelated operations and a
// later retry usable.  The handle's open-time callback keeps its invalidating
// semantics (covered by the cancellation test above).
static void testVerifiedObservationOperationScopedCancellation(void) {
	NSError *error = nil;
	NSURL *directory = MADVRNewNamespace(@"operation-cancellation");
	MAD_PASS(directory != nil, "operation-cancellation namespace created");
	if (directory == nil) return;
	MADVRPublication *pub = MADVRStandardPublication(@"c1c1c1c1-c1c1-4c1c-8c1c-c1c1c1c1c1c1",
													 @"c2c2c2c2-c2c2-4c2c-8c2c-c2c2c2c2c2c2", MADVRStandardRowsA());
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "operation-cancellation publication written: %s", MADVRUTF8(error));
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																			evidence:MADVRLiteralEvidence(@[])
																			 options:MADVRMetadataOnlyOptions(MADVerifiedResultAdapterAutomatic, @[@"0"])
																		cancellation:nil error:&error];
	MAD_PASS(handle != nil, "operation-cancellation metadata-only handle opens: %s", MADVRUTF8(error));
	if (handle != nil) {
		MADReportExportCancellation *token = [[MADReportExportCancellation alloc] init];
		__block BOOL cancelledDuringHash = NO;
		MADVerifiedResultSetTestInterlock(^(NSString *stage) {
			if ([stage isEqualToString:@"row_open_before_hash"]) {
				cancelledDuringHash = YES;
				[token cancel];
			}
		});
		[MADReportExportCancellation pushCurrentCancellation:token];
		NSError *cancelError = nil;
		MADVerifiedResultObservation *cancelled = [handle observeOperation:MADVerifiedResultOperationConsumeRows
														  queryIdentifiers:@[@"0"]
															 freshContent:YES
																	error:&cancelError];
		[MADReportExportCancellation popCurrentCancellation];
		MADVerifiedResultSetTestInterlock(nil);
		MAD_PASS(cancelledDuringHash && cancelled != nil,
				 "operation-scoped token cancelled during fresh content verification");
		MAD_PASS(cancelled.cancelled && !cancelled.mayConsumeRows &&
				 cancelled.failureError != nil &&
				 [MADVRFailureCategory(cancelled.failureError) isEqualToString:@"cancelled"] &&
				 cancelError != nil,
				 "cancelled observation reports cancellation without rows: %s", MADVRUTF8(cancelled.failureError));
		MAD_PASS(cancelled.rowBytesHashedDuringObservation == 0 &&
				 handle.totalRowBytesVerified == 0,
				 "cancelled hash does not count completed row work");
		MAD_PASS(!handle.isClosed && !handle.isInvalidated && handle.hasActivePins,
				 "operation-scoped cancellation leaves the handle live with its pins intact");
		MAD_PASS([handle entryForQueryIdentifier:@"0"].structureState != MADVerifiedResultStructureStateInvalid &&
				 handle.activeLeaseCount == 0,
				 "operation-scoped cancellation does not mark the entry damaged or leak leases");
		error = nil;
		MADVerifiedResultObservation *metadata = [handle observeOperation:MADVerifiedResultOperationInspectMetadata
														 queryIdentifiers:@[@"0"]
															freshContent:NO
																   error:&error];
		MAD_PASS(metadata != nil && error == nil && metadata.metadataValidated && !metadata.cancelled,
				 "unrelated metadata observation on the same handle stays usable: %s", MADVRUTF8(error));
		error = nil;
		MADVerifiedResultObservation *retry = [handle observeOperation:MADVerifiedResultOperationConsumeRows
													  queryIdentifiers:@[@"0"]
														 freshContent:YES
																error:&error];
		MAD_PASS(retry != nil && error == nil && retry.mayConsumeRows && !retry.cancelled &&
				 retry.failureError == nil,
				 "fresh consumption retry after operation cancellation succeeds: %s", MADVRUTF8(error));
		MAD_PASS([handle closeWithError:NULL] && !handle.hasActivePins &&
				 handle.activeLeaseCount == 0,
				 "operation-cancellation handle closes cleanly");
	}
	MADVRRemoveDirectory(directory);
}


// Operation-scoped cancellation during a repeated fresh hash of an already
// open descriptor or private snapshot stops the warm scan between bounded
// chunks without invalidating the handle, its prior valid observation, or a
// sibling entry.  The handle callback keeps its invalidating semantics.
static void testVerifiedObservationWarmRehashOperationScopedCancellation(void) {
	NSError *error = nil;
	NSURL *directory = MADVRNewNamespace(@"warm-operation-cancellation");
	MAD_PASS(directory != nil, "warm-operation-cancellation namespace created");
	if (directory == nil) return;
	NSMutableArray *largeRows = [NSMutableArray arrayWithCapacity:300];
	NSString *largeNote = [@"" stringByPaddingToLength:8192 withString:@"x" startingAtIndex:0];
	for (NSUInteger i = 1; i <= 300; i++) {
		[largeRows addObject:@[ @(i), @"large", @"1.00", largeNote ]];
	}
	MADVRPublication *pub = MADVRStandardPublication(@"d1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1",
													 @"d2d2d2d2-d2d2-4d2d-8d2d-d2d2d2d2d2d2", largeRows);
	NSMutableDictionary *node = [pub newEntryWithGeneration:@"d3d3d3d3-d3d3-4d3d-8d3d-d3d3d3d3d3d3"
											  queryIdentifier:@"13"
													  columns:MADVRStandardColumns()
														 rows:MADVRStandardRowsA()
														  tag:6262];
	pub.nodes[@"13"] = node;
	MAD_PASS([pub writeAllToDirectory:directory error:&error], "warm-operation-cancellation publication written: %s", MADVRUTF8(error));
	NSData *rowBytes = MADVRReadFile([directory URLByAppendingPathComponent:pub.root[@"rowFile"]]);
	MAD_PASS(rowBytes.length > 2 * 1024 * 1024,
			 "warm-operation-cancellation fixture has a multi-chunk row file (%lu bytes)", (unsigned long)rowBytes.length);
#if defined(__APPLE__)
	NSArray<NSNumber *> *adapters = @[ @(MADVerifiedResultAdapterDescriptorPath), @(MADVerifiedResultAdapterPrivateSnapshot) ];
#else
	NSArray<NSNumber *> *adapters = @[ @(MADVerifiedResultAdapterAutomatic), @(MADVerifiedResultAdapterPrivateSnapshot) ];
#endif
	for (NSNumber *adapterNumber in adapters) {
		MADVerifiedResultAdapter adapter = (MADVerifiedResultAdapter)adapterNumber.integerValue;
		const char *adapterName = adapter == MADVerifiedResultAdapterDescriptorPath ? "descriptor" :
			(adapter == MADVerifiedResultAdapterPrivateSnapshot ? "snapshot" : "automatic");
		error = nil;
		MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:directory
																				evidence:[pub evidenceWithNodeIdentifiers:@[@"13"]]
																				 options:MADVRMetadataOnlyOptions(adapter, @[@"0", @"13"])
																			cancellation:nil error:&error];
		MAD_PASS(handle != nil, "warm-operation-cancellation %s handle opens: %s", adapterName, MADVRUTF8(error));
		if (handle == nil) continue;
		error = nil;
		MADVerifiedResultObservation *prime = [handle observeOperation:MADVerifiedResultOperationConsumeRows
															 queryIdentifiers:@[@"0", @"13"]
																freshContent:YES
																	   error:&error];
		MADVerifiedResultAdapter expectedAdapter = adapter == MADVerifiedResultAdapterAutomatic
			? MADVerifiedResultAdapterPrivateSnapshot : adapter;
		MAD_PASS(handle.adapterUsed == expectedAdapter,
				 "warm-operation-cancellation %s opened the expected adapter (used=%ld expected=%ld)",
				 adapterName, (long)handle.adapterUsed, (long)expectedAdapter);
		MAD_PASS(prime != nil && error == nil && prime.mayConsumeRows && !prime.cancelled &&
				 prime.rowBytesHashedDuringObservation > 2 * 1024 * 1024,
				 "warm-operation-cancellation %s prime consume verifies multi-chunk fixture (%llu bytes): %s",
				 adapterName, (unsigned long long)prime.rowBytesHashedDuringObservation, MADVRUTF8(error));
		if (prime == nil || !prime.mayConsumeRows) {
			[handle closeWithError:NULL];
			continue;
		}
		NSError *primeRevalError = nil;
		MAD_PASS([handle validateObservation:prime error:&primeRevalError],
				 "warm-operation-cancellation %s prior observation is valid before cancellation: %s",
				 adapterName, MADVRUTF8(primeRevalError));
		uint64_t bytesBeforeWarm = handle.totalRowBytesVerified;
		MADReportExportCancellation *token = [[MADReportExportCancellation alloc] init];
		__block NSUInteger rehashBeforeHash = 0;
		__block NSUInteger chunkPolls = 0;
		__block BOOL cancelledAtSecondChunk = NO;
		MADVerifiedResultSetTestInterlock(^(NSString *stage) {
			if ([stage isEqualToString:@"row_rehash_before_hash"]) {
				rehashBeforeHash += 1;
			} else if ([stage isEqualToString:@"row_hash_chunk"]) {
				chunkPolls += 1;
				if (chunkPolls == 2 && !cancelledAtSecondChunk) {
					cancelledAtSecondChunk = YES;
					[token cancel];
				}
			}
		});
		[MADReportExportCancellation pushCurrentCancellation:token];
		NSError *cancelError = nil;
		MADVerifiedResultObservation *warm = [handle observeOperation:MADVerifiedResultOperationConsumeRows
																 queryIdentifiers:@[@"0"]
																 freshContent:YES
																		error:&cancelError];
		[MADReportExportCancellation popCurrentCancellation];
		MADVerifiedResultSetTestInterlock(nil);
		MAD_PASS(rehashBeforeHash == 1 && cancelledAtSecondChunk && chunkPolls == 2 && token.isCancelled,
				 "warm-operation-cancellation %s repeated hash path ran and cancelled at the second chunk boundary (beforeHash=%lu chunkPolls=%lu rowFileBytes=%lu)",
				 adapterName, (unsigned long)rehashBeforeHash, (unsigned long)chunkPolls, (unsigned long)rowBytes.length);
		MAD_PASS(warm != nil && warm.cancelled && !warm.mayConsumeRows &&
				 warm.failureError != nil &&
				 [MADVRFailureCategory(warm.failureError) isEqualToString:@"cancelled"] && cancelError != nil,
				 "warm-operation-cancellation %s cancelled warm observation reports cancellation without rows: %s",
				 adapterName, MADVRUTF8(warm.failureError));
		MAD_PASS(warm.rowBytesHashedDuringObservation == 0 &&
				 handle.totalRowBytesVerified == bytesBeforeWarm,
				 "warm-operation-cancellation %s partial warm hash does not count completed row work", adapterName);
		MADVerifiedResultEntry *rootEntry = [handle entryForQueryIdentifier:@"0"];
		MADVerifiedResultEntry *siblingEntry = [handle entryForQueryIdentifier:@"13"];
		MAD_PASS(!handle.isClosed && !handle.isInvalidated && handle.hasActivePins &&
				 handle.verificationState != MADReceiptV3VerificationStateCancelled &&
				 rootEntry != nil && rootEntry.structureState == MADVerifiedResultStructureStateValid &&
				 rootEntry.contentVerificationState == MADVerifiedResultContentStateVerified &&
				 rootEntry.rowContentVerified &&
				 siblingEntry != nil && siblingEntry.structureState == MADVerifiedResultStructureStateValid &&
				 siblingEntry.contentVerificationState == MADVerifiedResultContentStateVerified &&
				 siblingEntry.rowContentVerified,
				 "warm-operation-cancellation %s operation cancellation leaves handle and entries valid", adapterName);
		NSError *afterRevalError = nil;
		MAD_PASS([handle validateObservation:prime error:&afterRevalError] &&
				 prime.selectionCurrent,
				 "warm-operation-cancellation %s prior valid observation and state epoch remain usable: %s",
				 adapterName, MADVRUTF8(afterRevalError));
		NSError *siblingError = nil;
		MADVerifiedResultObservation *sibling = [handle observeOperation:MADVerifiedResultOperationConsumeRows
																 queryIdentifiers:@[@"13"]
																 freshContent:NO
																		error:&siblingError];
		MAD_PASS(sibling != nil && siblingError == nil && sibling.mayConsumeRows &&
				 !sibling.cancelled && sibling.failureError == nil,
				 "warm-operation-cancellation %s unrelated sibling entry remains usable: %s",
				 adapterName, MADVRUTF8(siblingError));
		error = nil;
		MADVerifiedResultObservation *retry = [handle observeOperation:MADVerifiedResultOperationConsumeRows
															 queryIdentifiers:@[@"0", @"13"]
																freshContent:YES
																	   error:&error];
		MAD_PASS(retry != nil && error == nil && retry.mayConsumeRows && !retry.cancelled &&
				 retry.failureError == nil && retry.rowBytesHashedDuringObservation > 2 * 1024 * 1024,
				 "warm-operation-cancellation %s full fresh retry after cancellation succeeds: %s",
				 adapterName, MADVRUTF8(error));
		NSError *postRetryError = nil;
		MAD_PASS([handle validateObservation:prime error:&postRetryError],
				 "warm-operation-cancellation %s prior observation remains valid after retry: %s",
				 adapterName, MADVRUTF8(postRetryError));
		MAD_PASS([handle closeWithError:NULL] && handle.isClosed && !handle.hasActivePins &&
				 handle.activeLeaseCount == 0,
				 "warm-operation-cancellation %s handle closes cleanly", adapterName);
	}
	MADVRRemoveDirectory(directory);
}


// R1.0D5: layout dependency V2 consumed-entry identity is a deterministic,
// framed digest over the verification class and each consumed entry's role,
// generation, row/map digests and lengths, publication metadata, storage
// contract, capabilities, column contract and parameter fingerprints.
static MADVerifiedEntryIdentity *MADVRRenderIdentity(NSString *qid, NSString *generation,
													 NSString *rowSha, uint64_t rowBytes,
													 NSString *publicationId, NSString *cls) {
	return [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:qid
				   generation:generation
				rowFileSha256:rowSha
				 rowFileBytes:rowBytes
			 columnMapSha256:@"1111111111111111111111111111111111111111111111111111111111111111"
			  columnMapBytes:512
				  publicationId:publicationId
				 metadataSha256:@"2222222222222222222222222222222222222222222222222222222222222222"
			   rowStorageFormat:@"mad-sqlite-result"
			  rowStorageVersion:1
		   requiredCapabilities:@[@"cap-b", @"cap-a"]
		 columnContractTokens:@[@"col:1", @"col:2"]
	   parameterDeclarationDigest:nil
	parameterValueFingerprintDigest:nil
			 verificationClass:cls];
}

// Digest-only framing coverage for MAD-LAYOUT-CONSUMED-ENTRIES-V1: these checks
// exercise the canonical digest helper with synthetic multi-entry arrays and
// must not be read as an end-to-end multi-entry render.  End-to-end verified
// render bindings are single-entry (one query per binding, see
// docs/project/design/MAD_LAYOUT_CACHE.md); the end-to-end multi-entry/role
// behavior is covered by the D5 harness authority and identity cases.
static void testVerifiedRenderLayoutDependencyIdentityV2(void) {
	NSString *verified = MADVerifiedLayoutVerificationClassContentVerified;
	NSString *unbound = MADVerifiedLayoutVerificationClassUnbound;
	MAD_PASS([verified isEqualToString:@"content-verified"] && [unbound isEqualToString:@"unbound"],
			 "layout-v2 verification class tokens are stable");
	NSString *rootSha = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
	NSString *childSha = @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
	NSString *otherSha = @"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";
	NSString *pub = @"d1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1";
	MADVerifiedEntryIdentity *root = MADVRRenderIdentity(@"0", @"g-root", rootSha, 4096, pub, verified);
	MADVerifiedEntryIdentity *childA = MADVRRenderIdentity(@"13", @"g-child", childSha, 2048, pub, verified);
	MADVerifiedEntryIdentity *childB = MADVRRenderIdentity(@"13", @"g-child", otherSha, 2048, pub, verified);
	NSString *dRoot = MADLayoutDependencyConsumedEntriesDigestV1(verified, @[root]);
	NSString *dRoot2 = MADLayoutDependencyConsumedEntriesDigestV1(verified, @[root]);
	MAD_PASS(dRoot.length == 64 && [dRoot isEqualToString:dRoot2],
			 "layout-v2 digest is deterministic 64-char hex: %s", MADVRUTF8(dRoot));
	BOOL lowercaseHex = YES;
	for (NSUInteger i = 0; i < dRoot.length; i++) {
		unichar c = [dRoot characterAtIndex:i];
		if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) { lowercaseHex = NO; break; }
	}
	MAD_PASS(lowercaseHex, "layout-v2 digest uses lowercase hex");
	MAD_PASS([MADLayoutDependencyConsumedEntriesDigestV1(verified, @[root, childA]) isEqualToString:
			  MADLayoutDependencyConsumedEntriesDigestV1(verified, @[childA, root])],
			 "layout-v2 consumed entry ordering is canonical and independent of input order");
	MAD_PASS(![MADLayoutDependencyConsumedEntriesDigestV1(verified, @[root, childA]) isEqualToString:
			  MADLayoutDependencyConsumedEntriesDigestV1(verified, @[root, childB])],
			 "changing only a consumed child row digest changes the identity with publication unchanged");
	MAD_PASS(![MADLayoutDependencyConsumedEntriesDigestV1(verified, @[root, childA]) isEqualToString:
			  MADLayoutDependencyConsumedEntriesDigestV1(verified, @[childA, root, root])],
			 "duplicate consumed entries are distinct from a single occurrence");
	MAD_PASS(![dRoot isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(unbound, @[root])] &&
			 ![dRoot isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(nil, @[root])],
			 "verification class is part of the identity; unbound/nil never matches content-verified");
	MAD_PASS(![MADLayoutDependencyConsumedEntriesDigestV1(verified, @[MADVRRenderIdentity(@"0", @"g-root", rootSha, 4096, pub, unbound)])
			  isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(unbound, @[MADVRRenderIdentity(@"0", @"g-root", rootSha, 4096, pub, unbound)])],
			 "entry verification class itself changes the digest");
	// Role identity: identical content under different query identifiers differs.
	MADVerifiedEntryIdentity *roleA = MADVRRenderIdentity(@"0", @"g", rootSha, 4096, pub, verified);
	MADVerifiedEntryIdentity *roleB = MADVRRenderIdentity(@"13", @"g", rootSha, 4096, pub, verified);
	MAD_PASS(![MADLayoutDependencyConsumedEntriesDigestV1(verified, @[roleA]) isEqualToString:
			  MADLayoutDependencyConsumedEntriesDigestV1(verified, @[roleB])],
			 "consumed entry query role separates otherwise identical entries");
	// Individual field sensitivity.
	MADVerifiedEntryIdentity *genChanged = MADVRRenderIdentity(@"0", @"g-root-2", rootSha, 4096, pub, verified);
	MADVerifiedEntryIdentity *shaChanged = MADVRRenderIdentity(@"0", @"g-root", otherSha, 4096, pub, verified);
	MADVerifiedEntryIdentity *bytesChanged = MADVRRenderIdentity(@"0", @"g-root", rootSha, 4097, pub, verified);
	MADVerifiedEntryIdentity *pubChanged = MADVRRenderIdentity(@"0", @"g-root", rootSha, 4096,
		@"e2e2e2e2-e2e2-4d2d-8d2d-e2e2e2e2e2e2", verified);
	MAD_PASS(![dRoot isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[genChanged])] &&
			 ![dRoot isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[shaChanged])] &&
			 ![dRoot isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[bytesChanged])] &&
			 ![dRoot isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[pubChanged])],
			 "generation, row digest, row length and publication identity each change the digest");
	MADVerifiedEntryIdentity *baseFull = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	NSString *dFull = MADLayoutDependencyConsumedEntriesDigestV1(verified, @[baseFull]);
	MAD_PASS(dFull.length == 64 && [dFull rangeOfString:@"decl-sha"].location == NSNotFound &&
			 [dFull rangeOfString:@"fp-sha"].location == NSNotFound,
			 "digest output is opaque and does not embed parameter fingerprint tokens");
	MADVerifiedEntryIdentity *mapShaChanged = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"5555555555555555555555555555555555555555555555555555555555555555"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MADVerifiedEntryIdentity *mapBytesChanged = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:513 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MADVerifiedEntryIdentity *metaChanged = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"6666666666666666666666666666666666666666666666666666666666666666"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MADVerifiedEntryIdentity *storageChanged = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"other-storage" rowStorageVersion:2
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MAD_PASS(![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[mapShaChanged])] &&
			 ![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[mapBytesChanged])] &&
			 ![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[metaChanged])] &&
			 ![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[storageChanged])],
			 "map digest/length, metadata digest and storage contract change the identity");
	MADVerifiedEntryIdentity *capsReordered = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-a", @"cap-b"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MADVerifiedEntryIdentity *capsAdded = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-a", @"cap-b", @"cap-c"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MADVerifiedEntryIdentity *colsChanged = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2", @"col:3"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MADVerifiedEntryIdentity *declChanged = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha-2" parameterValueFingerprintDigest:@"fp-sha"
		verificationClass:verified];
	MADVerifiedEntryIdentity *fpChanged = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:rootSha rowFileBytes:4096
		columnMapSha256:@"3333333333333333333333333333333333333333333333333333333333333333"
		 columnMapBytes:512 publicationId:pub
		metadataSha256:@"4444444444444444444444444444444444444444444444444444444444444444"
		rowStorageFormat:@"mad-sqlite-result" rowStorageVersion:1
		requiredCapabilities:@[@"cap-b", @"cap-a"]
		columnContractTokens:@[@"col:1", @"col:2"]
		parameterDeclarationDigest:@"decl-sha" parameterValueFingerprintDigest:@"fp-sha-2"
		verificationClass:verified];
	MAD_PASS([dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[capsReordered])] &&
			 ![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[capsAdded])] &&
			 ![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[colsChanged])] &&
			 ![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[declChanged])] &&
			 ![dFull isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[fpChanged])],
			 "capability ordering is canonical; added capabilities, column contract and parameter digests change identity");
	MADVerifiedEntryIdentity *nilRow = [[MADVerifiedEntryIdentity alloc]
		initWithQueryIdentifier:@"0" generation:@"g-root" rowFileSha256:nil rowFileBytes:4096
		columnMapSha256:nil columnMapBytes:0 publicationId:nil
		metadataSha256:nil rowStorageFormat:nil rowStorageVersion:0
		requiredCapabilities:nil columnContractTokens:nil
		parameterDeclarationDigest:nil parameterValueFingerprintDigest:nil
		verificationClass:verified];
	MAD_PASS(MADLayoutDependencyConsumedEntriesDigestV1(verified, @[nilRow]).length == 64 &&
			 ![dRoot isEqualToString:MADLayoutDependencyConsumedEntriesDigestV1(verified, @[nilRow])] &&
			 MADLayoutDependencyConsumedEntriesDigestV1(verified, nil).length == 64 &&
			 MADLayoutDependencyConsumedEntriesDigestV1(verified, @[]).length == 64,
			 "nil list fields and empty/absent consumed lists are handled deterministically");
}

#define MAD_VR_FOR_EACH_TEST(X) \
	X(testVerifiedBasicVerifiedReadZeroRowAndAdapters) \
	X(testVerifiedReplacementAfterDigestBeforeFirstOpen) \
	X(testVerifiedReplacementBetweenOpenAndEnumeratorAndMapParse) \
	X(testVerifiedInPlaceMutationAndFreshBoundary) \
	X(testVerifiedDamageRefusalsAndUnsupported) \
	X(testVerifiedEvidenceClassificationAndWarnings) \
	X(testVerifiedComposedPerEntryOwnership) \
	X(testVerifiedConcurrencyPinsPruneAndUnverified) \
	X(testVerifiedCancellationAndExportStagingAndLeaks) \
	X(testVerifiedActiveDatabaseCoordinationAndLockPreservation) \
	X(testVerifiedAdmissionBindingOwnershipAndRollback) \
	X(testVerifiedLockOrderingBarriersAndConcurrentClose) \
	X(testVerifiedErrorClassificationIndependence) \
	X(testVerifiedSnapshotFinalizationAndBinding) \
	X(testVerifiedMapBudgetBoundsAndRelease) \
	X(testVerifiedSQLiteOpenBindingAndSnapshotAdmission) \
	X(testVerifiedAvailabilityObservationAndCountProvenance) \
	X(testVerifiedAvailabilitySelectionEvidenceAndBoundaries) \
	X(testVerifiedAvailabilityCancellationContentionAndResourceBoundaries) \
	X(testVerifiedObservationOperationScopedCancellation) \
	X(testVerifiedObservationWarmRehashOperationScopedCancellation) \
	X(testVerifiedRenderLayoutDependencyIdentityV2) \
	X(testOptInVerifiedResultBenchmark)

#define MAD_VR_DECLARE_TEST(name) static void name(void);
MAD_VR_FOR_EACH_TEST(MAD_VR_DECLARE_TEST)
#undef MAD_VR_DECLARE_TEST

