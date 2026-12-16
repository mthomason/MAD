//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIGenerations.m
//  mad
//

#import "MADCLIGenerations.h"
#import "MADCLIKit.h"

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADQLError.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqQuery.h>

#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseType.h>

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADSHA256.h>

#import <Foundation/NSPropertyList.h>

#include <stdlib.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

static NSString *const MADCLIManifestFileName = @"generation.json";

NSDictionary<NSString *, id> *MADCLIColumnMapAtURL(NSURL *url) {
	if (url == nil) return nil;
	NSData *data = [NSData dataWithContentsOfURL: url options: 0 error: NULL];
	if (data == nil) return nil;
	id plist = [NSPropertyListSerialization propertyListWithData: data
														 options: NSPropertyListImmutable
														  format: NULL
														   error: NULL];
	return [plist isKindOfClass: [NSDictionary class]] ? plist : nil;
}

/// A receipt is the commit point; make it durable before the refresh reports
/// success.  The rename that installed it is atomic, and these syncs cover the
/// contents and the directory entry.
BOOL MADCLISyncPublicationPath(NSString *path, BOOL directory __unused) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	int length = MultiByteToWideChar(CP_UTF8, 0, path.UTF8String, -1, NULL, 0);
	if (length <= 0) return NO;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NO;
	MultiByteToWideChar(CP_UTF8, 0, path.UTF8String, -1, wide, length);
	HANDLE handle = CreateFileW(wide, GENERIC_READ | GENERIC_WRITE,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING,
								directory ? FILE_FLAG_BACKUP_SEMANTICS : FILE_ATTRIBUTE_NORMAL, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	BOOL flushed = FlushFileBuffers(handle) != 0;
	CloseHandle(handle);
	return flushed;
#else
	int fd = open(path.fileSystemRepresentation, O_RDONLY);
	if (fd < 0) return NO;
	BOOL synced = fsync(fd) == 0;
	close(fd);
	return synced;
#endif
}

BOOL MADCLISyncPublicationParentDirectory(NSString *path) {
	return MADCLISyncPublicationPath(path.stringByDeletingLastPathComponent, YES);
}

static NSURL *MADCLIDocumentURL(id<MADDocumentDataProtocol> document) {
	if ([document respondsToSelector: @selector(fileURL)]) return [(id)document fileURL];
	return nil;
}

static NSDateFormatter *MADCLIIsoFormatter(void) {
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return formatter;
}

static NSURL *MADCLICacheDirectory(id<MADDocumentDataProtocol> document) {
	NSURL *url = document.urlDataTableCache;
	return [url URLByDeletingLastPathComponent];
}

static NSURL *MADCLIManifestURL(id<MADDocumentDataProtocol> document) {
	return [MADCLICacheDirectory(document) URLByAppendingPathComponent: MADCLIManifestFileName];
}

static NSDictionary *MADCLIManifestEntryForGeneration(NSDictionary *manifest, NSString *generation) {
	if ([manifest[@"generation"] isEqualToString: generation]) return manifest;
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) {
			NSDictionary *node = nodes[key];
			if ([node[@"generation"] isEqualToString: generation]) return node;
		}
	}
	return nil;
}

/// A retained column map beside no row database is not a zero-row result: it is a
/// purged or damaged cache.  Refuse it rather than opening an empty table, which
/// would make a data loss look like a successful zero-row generation.
static BOOL MADCLIVerifyRetainedRows(NSDictionary *manifest,
									 NSString *generation,
									 id<MADDocumentDataProtocol> document,
									 NSError **error) {
	NSDictionary *entry = MADCLIManifestEntryForGeneration(manifest, generation);
	if (entry == nil) return YES;
	NSNumber *rowCount = entry[@"rowCount"];
	NSString *rowFile = entry[@"rowFile"];
	if (rowCount.integerValue <= 0 || rowFile.length == 0) return YES;
	NSURL *url = [MADCLICacheDirectory(document) URLByAppendingPathComponent: rowFile];
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: url.path error: NULL];
	if (attributes != nil && [attributes[NSFileSize] unsignedLongLongValue] > 0) return YES;
	if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
									   [NSString stringWithFormat: @"The retained generation '%@' is missing its row database.", generation],
									   @"result", nil, nil);
	return NO;
}

static NSString *MADCLIEncodingForColumn(MADDataColumn *column) {
	switch (column.type) {
		case MADDataTypeInteger:
		case MADDataTypeInt24:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeShort:
		case MADDataTypeYear:
		case MADDataTypeEnum:
		case MADDataTypeSet:
			return @"number";
		case MADDataTypeDecimal:
		case MADDataTypeNumber:
		case MADDataTypeFloat:
		case MADDataTypeDouble:
			return @"decimal-string";
		case MADDataTypeBit:
			return @"boolean";
		case MADDataTypeBlob:
		case MADDataTypeImage:
		case MADDataTypeGeometry:
			return @"base64";
		default:
			return @"string";
	}
}

static NSArray<NSDictionary *> *MADCLIColumnsForResult(MADDataResult *result) {
	NSMutableArray *columns = [NSMutableArray array];
	for (NSString *key in result.columnKeys) {
		MADDataColumn *column = result.columns[key];
		if (column == nil) continue;
		[columns addObject: @{
			@"key": key,
			@"name": key,
			@"type": NSStringFromMADDataType(column.type),
			@"encoding": MADCLIEncodingForColumn(column),
		}];
	}
	return columns;
}

static NSDictionary *MADCLIEndpointObjectForDatabase(RptqDatabase *database) {
	NSObject<MADConnectionsPropertiesProtocol> *stored =
		(NSObject<MADConnectionsPropertiesProtocol> *)database.ownedByUser;
	if (stored == nil) return @{};
	NSString *driver = @"unknown";
	if (stored.databaseType == MADDatabaseTypeSqlite3) driver = @"sqlite3";
	else if (stored.databaseType == MADDatabaseTypeMySQL) driver = @"mysql";
	else if (stored.databaseType == MADDatabaseTypePostgres) driver = @"postgres";
	else if (stored.databaseType == MADDatabaseTypeTDS) driver = @"sqlserver";
	NSMutableDictionary *endpoint = [NSMutableDictionary dictionary];
	endpoint[@"driver"] = driver;
	if (stored.host.length > 0) endpoint[@"host"] = stored.host;
	if (stored.port > 0) endpoint[@"port"] = @(stored.port);
	if (stored.database.length > 0) endpoint[@"database"] = stored.database;
	if ([driver isEqualToString: @"sqlserver"] && stored.server.length > 0) endpoint[@"instance"] = stored.server;
	return endpoint;
}

NSString *MADCLIDocumentFingerprint(NSURL *documentURL, NSError **error) {
	NSError *readError = nil;
	NSData *data = documentURL != nil
		? [NSData dataWithContentsOfURL: documentURL options: 0 error: &readError] : nil;
	if (data == nil) {
		if (error) *error = readError ?: MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
														@"The document definition could not be read.",
														@"result", nil, nil);
		return nil;
	}
	return [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]];
}

static BOOL MADCLICopyRetainedMap(MADDataResult *result, NSURL *cacheDirectory, NSString *generation, NSError **error) {
	if (result == nil || generation.length == 0) return YES;
	if (getenv("MAD_CLI_TEST_FAIL_RETAINED_MAP") != NULL) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"Injected retained-map failure.", @"refresh", nil, nil);
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *stable = result.columnMapURL;
	NSURL *retained = [cacheDirectory URLByAppendingPathComponent:
					   [generation stringByAppendingPathExtension: @"mdcache"]];
	if ([fileManager fileExistsAtPath: retained.path]) {
		if (!MADCLISyncPublicationPath(retained.path, NO)) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
											   @"The retained column map could not be flushed.", @"refresh", nil, nil);
			return NO;
		}
		if (!MADCLISyncPublicationParentDirectory(retained.path)) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
											   @"The retained column map directory could not be flushed.", @"refresh", nil, nil);
			return NO;
		}
		return YES;
	}

	NSDictionary *plist = MADCLIColumnMapAtURL(stable);
	if (![plist isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
										   @"The published column map could not be read.", @"refresh", nil, nil);
		return NO;
	}
	NSString *rowName = plist[@"urlFastCache"];
	NSString *expected = result.rowDatabaseURL.lastPathComponent;
	if (rowName.length > 0 && ![rowName isEqualToString: expected]) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_CONFLICT",
										   @"Another writer changed the published generation before it could be retained.",
										   @"refresh", nil, nil);
		return NO;
	}
	BOOL copied = [fileManager copyItemAtURL: stable toURL: retained error: error];
	if (copied && !MADCLISyncPublicationPath(retained.path, NO)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The retained column map could not be flushed.", @"refresh", nil, nil);
		return NO;
	}
	if (copied && !MADCLISyncPublicationParentDirectory(retained.path)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The retained column map directory could not be flushed.", @"refresh", nil, nil);
		return NO;
	}
	return copied;
}

static BOOL MADCLIReceiptVersionIsOne(id version) {
	if (![version isKindOfClass: [NSNumber class]]) return NO;
	// GNUstep may encode the integer 1 as a char-sized NSNumber, so do not use
	// objCType to distinguish it from a boolean; the exact value is what matters.
	return [(NSNumber *)version doubleValue] == 1.0;
}

static BOOL MADCLIValidateReceiptDocument(id<MADDocumentDataProtocol> document,
										  NSDictionary *manifest,
										  NSError **error);

BOOL MADCLIWriteGenerationManifest(id<MADDocumentDataProtocol> document, NSString *definitionFingerprint, NSError **error) {
	if (!MADCLIDocumentSupportsGenerationReceipts(document)) {
		// The app's MADocument cannot retain or install a generation map; its
		// cache remains the latest-only behavior it had before receipts.
		return YES;
	}
	MADDataResult *root = document.currentResult;
	if (root == nil || root.identifier.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The refresh produced no result to receipt.", @"refresh", nil, nil);
		return NO;
	}

	NSURL *cacheDirectory = MADCLICacheDirectory(document);
	NSFileManager *fileManager = [NSFileManager defaultManager];
	if (![fileManager createDirectoryAtURL: cacheDirectory withIntermediateDirectories: YES attributes: nil error: error]) {
		return NO;
	}
	NSString *generation = root.identifier;
	if (!MADCLICopyRetainedMap(root, cacheDirectory, generation, error)) return NO;

	NSMutableDictionary<NSString *, NSDictionary *> *nodes = [NSMutableDictionary dictionary];
	for (NSNumber *queryIdentifier in document.nodeResults) {
		MADDataResult *node = document.nodeResults[queryIdentifier];
		if (node.identifier.length == 0) continue;
		if (!MADCLICopyRetainedMap(node, cacheDirectory, node.identifier, error)) return NO;
		nodes[queryIdentifier.stringValue] = @{
			@"generation": node.identifier,
			@"columnMapFile": node.columnMapURL.lastPathComponent ?: @"",
			@"rowFile": node.rowDatabaseURL.lastPathComponent ?: @"",
			@"rowCount": @(node.numberOfRows),
			@"columns": MADCLIColumnsForResult(node),
		};
	}

	// The receipt is the commit point, so the rows it names must be durable
	// first; the result table commits with synchronous=OFF while it is being
	// built.  Sync every row database before the receipt can be written.
	NSMutableArray<MADDataResult *> *results = [NSMutableArray arrayWithObject: root];
	for (NSNumber *queryIdentifier in document.nodeResults) {
		MADDataResult *node = document.nodeResults[queryIdentifier];
		if (node != nil) [results addObject: node];
	}
	for (MADDataResult *result in results) {
		NSString *rowFile = result.identifier.length > 0
			? [result.identifier stringByAppendingPathExtension: @"maddb"] : nil;
		if (rowFile.length == 0) continue;
		// Sync the published copy, which for a promoted session result is in the
		// shared cache rather than the session's own row path.
		NSString *rowPath = [cacheDirectory.path stringByAppendingPathComponent: rowFile];
		if (!MADCLISyncPublicationPath(rowPath, NO)) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
											   @"The result rows could not be flushed before publication.",
											   @"refresh", nil, nil);
			return NO;
		}
	}

	NSMutableArray *sources = [NSMutableArray array];
	for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
		[sources addObject: MADCLIEndpointObjectForDatabase(database)];
	}

	NSString *publishedAt = [MADCLIIsoFormatter() stringFromDate: [NSDate date]];
	NSString *fingerprint = definitionFingerprint ?: MADCLIDocumentFingerprint(MADCLIDocumentURL(document), error);
	if (fingerprint == nil) return NO;

	NSDictionary *manifest = @{
		@"version": @1,
		@"generation": generation,
		@"publishedAt": publishedAt,
		@"definitionSha256": fingerprint,
		@"columnMapFile": [generation stringByAppendingPathExtension: @"mdcache"],
		@"rowFile": root.rowDatabaseURL.lastPathComponent ?: @"",
		@"rowCount": @(root.numberOfRows),
		@"columns": MADCLIColumnsForResult(root),
		@"nodes": nodes,
		@"sources": sources,
	};
	if (!MADCLIValidateReceiptDocument(document, manifest, error)) return NO;
	if (getenv("MAD_CLI_TEST_FAIL_RECEIPT") != NULL) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"Injected receipt write failure.", @"refresh", nil, nil);
		return NO;
	}
	NSData *data = MADCLIJSONData(manifest, error);
	if (data == nil) return NO;
	NSURL *manifestURL = MADCLIManifestURL(document);
	if (![data writeToURL: manifestURL options: NSDataWritingAtomic error: error]) return NO;
	if (!MADCLISyncPublicationPath(manifestURL.path, NO)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The generation receipt could not be flushed.", @"refresh", nil, nil);
		return NO;
	}
	if (!MADCLISyncPublicationParentDirectory(manifestURL.path)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The generation receipt directory could not be flushed.", @"refresh", nil, nil);
		return NO;
	}
	return YES;
}

BOOL MADCLIDocumentSupportsGenerationReceipts(id<MADDocumentDataProtocol> document) {
	return [document respondsToSelector: @selector(loadResultFromColumnMapURL:error:)] &&
		   [document respondsToSelector: @selector(installResult:forQueryIdentifier:isRoot:error:)];
}

static BOOL MADCLISafeReceiptFile(NSString *name) {
	if (name.length == 0 || name.length > 255) return NO;
	if ([name isEqualToString: @"."] || [name isEqualToString: @".."]) return NO;
	return [name rangeOfCharacterFromSet: [NSCharacterSet characterSetWithCharactersInString: @"/\\"]].location == NSNotFound;
}

static NSError *MADCLIReceiptError(NSString *message) {
	return MADQLErrorMake(MADQLErrorInput, @"E_GENERATION", message, @"result", nil, nil);
}

static BOOL MADCLIValidateReceiptEntry(NSDictionary *manifest,
									   NSString *generation,
									   NSDictionary *entry,
									   NSURL *cacheDirectory,
									   BOOL root,
									   NSError **error) {
	if (![generation isKindOfClass: [NSString class]] || generation.length == 0) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has an empty generation token.");
		return NO;
	}
	if (![entry isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has an invalid generation entry.");
		return NO;
	}
	NSString *mapFile = entry[@"columnMapFile"];
	NSString *rowFile = entry[@"rowFile"];
	NSNumber *rowCount = entry[@"rowCount"];
	NSArray *columns = entry[@"columns"];
	NSString *expectedMap = [generation stringByAppendingPathExtension: @"mdcache"];
	NSString *expectedRow = [generation stringByAppendingPathExtension: @"maddb"];
	if (![mapFile isKindOfClass: [NSString class]] || ![mapFile isEqualToString: expectedMap] ||
		!MADCLISafeReceiptFile(mapFile)) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's map does not name '%@'.", expectedMap]);
		return NO;
	}
	if (![rowFile isKindOfClass: [NSString class]] || ![rowFile isEqualToString: expectedRow] ||
		!MADCLISafeReceiptFile(rowFile)) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's row database does not name '%@'.", expectedRow]);
		return NO;
	}
	if (![rowCount isKindOfClass: [NSNumber class]] || rowCount.longLongValue < 0 ||
		rowCount.doubleValue != (double)rowCount.longLongValue) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has an invalid row count.");
		return NO;
	}
	if (![columns isKindOfClass: [NSArray class]]) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has an invalid column list.");
		return NO;
	}
	NSURL *mapURL = [cacheDirectory URLByAppendingPathComponent: mapFile];
	NSURL *rowURL = [cacheDirectory URLByAppendingPathComponent: rowFile];
	NSDictionary *map = MADCLIColumnMapAtURL(mapURL);
	if (![map isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's column map '%@' is missing or unreadable.", mapFile]);
		return NO;
	}
	NSString *mappedRow = map[@"urlFastCache"];
	if (![mappedRow isKindOfClass: [NSString class]] || ![mappedRow isEqualToString: rowFile]) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's column map '%@' points at a different row database.", mapFile]);
		return NO;
	}
	NSArray *receiptColumns = entry[@"columns"];
	NSArray *mapColumns = map[@"columnKeys"];
	NSDictionary *mapColumnPlist = map[@"columns"];
	if (![receiptColumns isKindOfClass: [NSArray class]] ||
		![mapColumns isKindOfClass: [NSArray class]] || receiptColumns.count != mapColumns.count ||
		![mapColumnPlist isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's columns do not match its column map '%@'.", mapFile]);
		return NO;
	}
	NSMutableSet<NSString *> *keys = [NSMutableSet set];
	for (NSUInteger index = 0; index < receiptColumns.count; index++) {
		id columnValue = receiptColumns[index];
		NSDictionary *receiptColumn = [columnValue isKindOfClass: [NSDictionary class]] ? columnValue : nil;
		NSString *key = receiptColumn[@"key"];
		if (![key isKindOfClass: [NSString class]] || key.length == 0 || [keys containsObject: key]) {
			if (error) *error = MADCLIReceiptError(@"The generation receipt has a missing or duplicate column key.");
			return NO;
		}
		[keys addObject: key];
		id mapKey = mapColumns[index];
		NSDictionary *mapColumn = [mapKey isKindOfClass: [NSString class]] ? mapColumnPlist[mapKey] : nil;
		if (![mapColumn isKindOfClass: [NSDictionary class]]) {
			if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
				@"The generation receipt's column map '%@' is missing the column '%@'.", mapFile, key]);
			return NO;
		}
		NSString *identifier = mapColumn[@"identifier"];
		if (![identifier isKindOfClass: [NSString class]] || ![identifier isEqualToString: key]) {
			if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
				@"The generation receipt's column map '%@' describes a different column than the receipt.", mapFile]);
			return NO;
		}
		NSString *receiptType = receiptColumn[@"type"];
		NSNumber *columnType = mapColumn[@"type"];
		NSString *mapType = [columnType isKindOfClass: [NSNumber class]]
			? NSStringFromMADDataType((MADDataType)columnType.shortValue) : nil;
		if (![receiptType isKindOfClass: [NSString class]] || mapType == nil ||
			![receiptType isEqualToString: mapType]) {
			if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
				@"The generation receipt's column map '%@' has a mismatched column type for '%@'.", mapFile, key]);
			return NO;
		}
	}
	NSNumber *mapRowCount = map[@"rowCounter"];
	if (![mapRowCount isKindOfClass: [NSNumber class]] ||
		mapRowCount.unsignedLongLongValue != (unsigned long long)rowCount.longLongValue) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's row count does not match its column map '%@'.", mapFile]);
		return NO;
	}
	NSDictionary *rowAttributes = [[NSFileManager defaultManager] attributesOfItemAtPath: rowURL.path error: NULL];
	if (rowAttributes == nil) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's row database '%@' is missing.", rowFile]);
		return NO;
	}
	if (rowCount.longLongValue > 0 && [rowAttributes[NSFileSize] unsignedLongLongValue] == 0) {
		if (error) *error = MADCLIReceiptError([NSString stringWithFormat:
			@"The generation receipt's row database '%@' is empty.", rowFile]);
		return NO;
	}
	if (!root && ![manifest[@"nodes"] isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has no node table.");
		return NO;
	}
	return YES;
}

static BOOL MADCLIValidateReceiptDocument(id<MADDocumentDataProtocol> document,
										  NSDictionary *manifest,
										  NSError **error) {
	id version = manifest[@"version"];
	if (!MADCLIReceiptVersionIsOne(version)) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_GENERATION",
										   @"The generation receipt uses an unsupported version; refresh it under this build.",
										   @"result", nil, nil);
		return NO;
	}
	NSString *generation = manifest[@"generation"];
	NSString *publishedAt = manifest[@"publishedAt"];
	NSString *fingerprint = manifest[@"definitionSha256"];
	if (![publishedAt isKindOfClass: [NSString class]] || MADCLIManifestPublishedAt(manifest) == nil) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has no valid publication time.");
		return NO;
	}
	if (![fingerprint isKindOfClass: [NSString class]] || fingerprint.length != 64 ||
		[fingerprint rangeOfCharacterFromSet: [[NSCharacterSet characterSetWithCharactersInString: @"0123456789abcdefABCDEF"] invertedSet]].location != NSNotFound) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has no valid definition fingerprint.");
		return NO;
	}
	if (![manifest[@"columns"] isKindOfClass: [NSArray class]] ||
		![manifest[@"sources"] isKindOfClass: [NSArray class]]) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt is missing its column or source table.");
		return NO;
	}
	NSURL *cacheDirectory = MADCLICacheDirectory(document);
	if (!MADCLIValidateReceiptEntry(manifest, generation, manifest, cacheDirectory, YES, error)) return NO;
	NSMutableSet<NSString *> *tokens = [NSMutableSet setWithObject: generation];
	NSDictionary *nodes = manifest[@"nodes"];
	if (![nodes isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt has no node table.");
		return NO;
	}
	for (NSString *key in nodes) {
		id nodeValue = nodes[key];
		if (![nodeValue isKindOfClass: [NSDictionary class]]) {
			if (error) *error = MADCLIReceiptError(@"The generation receipt has an invalid node entry.");
			return NO;
		}
		NSDictionary *node = nodeValue;
		NSString *token = node[@"generation"];
		if (![token isKindOfClass: [NSString class]] || [tokens containsObject: token]) {
			if (error) *error = MADCLIReceiptError(@"The generation receipt has a duplicate or invalid node generation.");
			return NO;
		}
		if (key.longLongValue <= 0 || ![key isEqualToString: [NSString stringWithFormat: @"%lld", key.longLongValue]]) {
			if (error) *error = MADCLIReceiptError(@"The generation receipt has an invalid node identifier.");
			return NO;
		}
		[tokens addObject: token];
		if (!MADCLIValidateReceiptEntry(manifest, token, node, cacheDirectory, NO, error)) return NO;
	}
	NSError *fingerprintError = nil;
	NSString *actual = MADCLIDocumentFingerprint(MADCLIDocumentURL(document), &fingerprintError);
	if (actual == nil) {
		if (error) *error = fingerprintError;
		return NO;
	}
	if (![fingerprint isEqualToString: actual]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   @"The document definition changed after this generation was published; refresh it.",
										   @"result", nil, nil);
		return NO;
	}
	return YES;
}

static NSError *MADCLIReceiptError(NSString *message);

static NSString *const MADCLIPublicationFormatFileName = @"publication-format.json";

static NSURL *MADCLIPublicationFormatURL(id<MADDocumentDataProtocol> document) {
	return [MADCLICacheDirectory(document) URLByAppendingPathComponent: MADCLIPublicationFormatFileName];
}

NSString *MADCLIFileSHA256(NSURL *fileURL) {
	if (fileURL == nil) return nil;
	NSData *data = [NSData dataWithContentsOfURL: fileURL options: 0 error: NULL];
	return data != nil ? [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]] : nil;
}

static BOOL MADCLIDigestIsHex64(id value) {
	if (![value isKindOfClass: [NSString class]] || [value length] != 64) return NO;
	return [value rangeOfCharacterFromSet:
			[[NSCharacterSet characterSetWithCharactersInString: @"0123456789abcdefABCDEF"] invertedSet]].location == NSNotFound;
}

NSDictionary<NSString *, id> *MADCLIReadPublicationFormatMarker(id<MADDocumentDataProtocol> document,
																 BOOL *exists,
																 NSError **error) {
	if (exists != NULL) *exists = NO;
	NSURL *url = MADCLIPublicationFormatURL(document);
	NSData *data = [NSData dataWithContentsOfURL: url options: 0 error: NULL];
	if (data == nil) {
		if ([[NSFileManager defaultManager] fileExistsAtPath: url.path]) {
			if (exists != NULL) *exists = YES;
			if (error) *error = MADCLIReceiptError(@"The publication-format marker cannot be read; check its permissions.");
		}
		return nil;
	}
	if (exists != NULL) *exists = YES;
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIReceiptError(@"The publication-format marker is malformed; refresh the document.");
		return nil;
	}
	NSDictionary *marker = object;
	if (!MADCLIReceiptVersionIsOne(marker[@"version"]) ||
		![marker[@"format"] isEqualToString: @"mad-generation"]) {
		if (error) *error = MADCLIReceiptError(@"The publication-format marker has an unsupported version or format.");
		return nil;
	}
	NSString *state = marker[@"state"];
	if (![state isKindOfClass: [NSString class]] ||
		!([state isEqualToString: @"pending"] || [state isEqualToString: @"committed"])) {
		if (error) *error = MADCLIReceiptError(@"The publication-format marker has an invalid state.");
		return nil;
	}
	if ([state isEqualToString: @"pending"]) {
		NSString *previousFormat = marker[@"previousFormat"];
		if (![previousFormat isKindOfClass: [NSString class]] ||
			!([previousFormat isEqualToString: @"legacy"] ||
			  [previousFormat isEqualToString: @"modern"] ||
			  [previousFormat isEqualToString: @"none"])) {
			if (error) *error = MADCLIReceiptError(@"The publication-format marker has an invalid prior format.");
			return nil;
		}
		id previous = marker[@"previousStableSha256"];
		if (previous != nil && ![previous isKindOfClass: [NSNull class]] && !MADCLIDigestIsHex64(previous)) {
			if (error) *error = MADCLIReceiptError(@"The publication-format marker has an invalid prior stable-map digest.");
			return nil;
		}
	}
	return marker;
}

BOOL MADCLIWritePublicationFormatMarker(id<MADDocumentDataProtocol> document,
										NSString *state,
										NSString *previousFormat,
										NSString *previousStableSha256,
										NSError **error) {
	NSMutableDictionary *marker = [@{
		@"version": @1,
		@"format": @"mad-generation",
		@"state": state,
	} mutableCopy];
	if ([state isEqualToString: @"pending"]) {
		marker[@"previousFormat"] = previousFormat ?: @"none";
		marker[@"previousStableSha256"] = previousStableSha256 ?: [NSNull null];
	} else if (![state isEqualToString: @"committed"]) {
		if (error) *error = MADCLIReceiptError(@"The publication-format marker state is invalid.");
		return NO;
	}
	NSData *data = MADCLIJSONData(marker, error);
	if (data == nil) return NO;
	NSURL *directory = MADCLICacheDirectory(document);
	if (![[NSFileManager defaultManager] createDirectoryAtURL: directory
								 withIntermediateDirectories: YES
												  attributes: @{ NSFilePosixPermissions: @(0700) }
													   error: error]) {
		return NO;
	}
	NSURL *url = MADCLIPublicationFormatURL(document);
	if (![data writeToURL: url options: NSDataWritingAtomic error: error]) return NO;
	if (!MADCLISyncPublicationPath(url.path, NO)) {
		if (error) *error = MADCLIReceiptError(@"The publication-format marker could not be flushed.");
		return NO;
	}
	if (!MADCLISyncPublicationParentDirectory(url.path)) {
		if (error) *error = MADCLIReceiptError(@"The publication-format marker directory could not be flushed.");
		return NO;
	}
	return YES;
}

BOOL MADCLICacheHasRetainedModernGeneration(id<MADDocumentDataProtocol> document) {
	NSURL *directory = MADCLICacheDirectory(document);
	NSString *stableName = document.urlDataTableCache.lastPathComponent;
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory.path
																					 error: NULL];
	for (NSString *name in names) {
		// A retained map is a generation-named .mdcache copy; the stable map keeps
		// its own name and is the one a legacy cache has.
		if ([name.pathExtension isEqualToString: @"mdcache"] &&
			(stableName.length == 0 || ![name isEqualToString: stableName])) {
			return YES;
		}
	}
	return NO;
}

MADCLIReceiptState MADCLIReadReceipt(id<MADDocumentDataProtocol> document,
									 NSDictionary **manifestOut,
									 NSError **error) {
	if (manifestOut != NULL) *manifestOut = nil;
	NSURL *manifestURL = MADCLIManifestURL(document);
	BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath: manifestURL.path];
	if (!exists) {
		// A receipt is mandatory once the cache has entered the modern format.
		// A genuine legacy cache has no receipt and no modern evidence; its
		// stable root map is the engine's commit point and stays readable.
		BOOL markerExists = NO;
		NSDictionary *marker = MADCLIReadPublicationFormatMarker(document, &markerExists, error);
		if (markerExists) {
			NSString *state = marker[@"state"];
			if ([state isEqualToString: @"committed"]) {
				if (error) *error = MADCLIReceiptError(@"The cache is a modern publication but its receipt is missing; refresh the document.");
				return MADCLIReceiptStateInvalid;
			}
			// A pending marker describes a transition whose receipt was not yet
			// committed.  Only a transition that began from a legacy publication
			// may fall back to it, and only while its stable map is unchanged.
			if ([marker[@"previousFormat"] isEqualToString: @"legacy"]) {
				id previousDigest = marker[@"previousStableSha256"];
				if (![previousDigest isKindOfClass: [NSString class]]) return MADCLIReceiptStateLegacy;
				NSString *currentDigest = MADCLIFileSHA256(document.urlDataTableCache);
				if (currentDigest != nil && [currentDigest isEqualToString: previousDigest]) {
					return MADCLIReceiptStateLegacy;
				}
			}
			if (error) *error = MADCLIReceiptError(
				@"The cache has an interrupted publication with no receipt; refresh the document.");
			return MADCLIReceiptStateInvalid;
		}
		if (MADCLICacheHasRetainedModernGeneration(document)) {
			if (error) *error = MADCLIReceiptError(
				@"The cache has modern retained generations but no receipt; refresh the document.");
			return MADCLIReceiptStateInvalid;
		}
		return MADCLIReceiptStateLegacy;
	}
	NSData *data = [NSData dataWithContentsOfURL: manifestURL options: 0 error: NULL];
	if (data == nil) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt cannot be read; check its permissions.");
		return MADCLIReceiptStateInvalid;
	}
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIReceiptError(@"The generation receipt is malformed or truncated; refresh the document.");
		return MADCLIReceiptStateInvalid;
	}
	NSDictionary *manifest = object;
	id version = manifest[@"version"];
	if (!MADCLIReceiptVersionIsOne(version)) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_GENERATION",
										   @"The generation receipt uses an unsupported version; refresh it under this build.",
										   @"result", nil, nil);
		return MADCLIReceiptStateInvalid;
	}
	if (!MADCLIValidateReceiptDocument(document, manifest, error)) return MADCLIReceiptStateInvalid;
	if (manifestOut != NULL) *manifestOut = manifest;
	return MADCLIReceiptStateValid;
}

NSDictionary *MADCLIReadGenerationManifest(id<MADDocumentDataProtocol> document, NSError **error) {
	NSDictionary *manifest = nil;
	MADCLIReceiptState state = MADCLIReadReceipt(document, &manifest, error);
	return state == MADCLIReceiptStateValid ? manifest : nil;
}

NSArray<NSString *> *MADCLIManifestGenerationTokens(NSDictionary *manifest) {
	NSMutableArray *tokens = [NSMutableArray array];
	if ([manifest[@"generation"] isKindOfClass: [NSString class]]) [tokens addObject: manifest[@"generation"]];
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in [nodes.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
			NSString *token = nodes[key][@"generation"];
			if ([token isKindOfClass: [NSString class]]) [tokens addObject: token];
		}
	}
	return tokens;
}

BOOL MADCLIVerifyGeneration(NSDictionary *manifest, id<MADDocumentDataProtocol> document,
							NSString *generation, NSError **error) {
	if (manifest == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
										   @"The document has no verification manifest; refresh it once under this build.",
										   @"result", nil, nil);
		return NO;
	}
	BOOL known = NO;
	for (NSString *token in MADCLIManifestGenerationTokens(manifest)) {
		if ([token isEqualToString: generation]) { known = YES; break; }
	}
	if (!known) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
										   [NSString stringWithFormat: @"The generation '%@' is not available.", generation],
										   @"result", nil, nil);
		return NO;
	}
	NSString *expected = manifest[@"definitionSha256"];
	NSString *actual = MADCLIDocumentFingerprint(MADCLIDocumentURL(document), error);
	if (actual == nil) return NO;
	if (expected.length > 0 && ![expected isEqualToString: actual]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   @"The document definition changed after this generation was published; refresh it.",
										   @"result", nil, nil);
		return NO;
	}
	NSURL *mapURL = MADCLIColumnMapURLForGeneration(manifest, document, generation);
	if (mapURL == nil || ![[NSFileManager defaultManager] fileExistsAtPath: mapURL.path]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
										   [NSString stringWithFormat: @"The retained generation '%@' is missing.", generation],
										   @"result", nil, nil);
		return NO;
	}
	if (!MADCLIVerifyRetainedRows(manifest, generation, document, error)) return NO;
	return YES;
}

NSURL *MADCLIColumnMapURLForGeneration(NSDictionary *manifest, id<MADDocumentDataProtocol> document, NSString *generation) {
	NSURL *cacheDirectory = MADCLICacheDirectory(document);
	if ([manifest[@"generation"] isEqualToString: generation]) {
		NSString *file = manifest[@"columnMapFile"];
		return file.length > 0 ? [cacheDirectory URLByAppendingPathComponent: file] : nil;
	}
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) {
			NSDictionary *node = nodes[key];
			if (![node[@"generation"] isEqualToString: generation]) continue;
			NSString *file = node[@"columnMapFile"];
			return file.length > 0 ? [cacheDirectory URLByAppendingPathComponent: file] : nil;
		}
	}
	return nil;
}

int64_t MADCLIQueryIdentifierForGeneration(NSDictionary *manifest, NSString *generation) {
	if ([manifest[@"generation"] isEqualToString: generation]) return 0;
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) {
			if ([nodes[key][@"generation"] isEqualToString: generation]) return key.longLongValue;
		}
	}
	return 0;
}

BOOL MADCLIInstallGeneration(id<MADDocumentDataProtocol> document,
							 NSDictionary *manifest,
							 NSString *generation,
							 NSError **error) {
	NSURL *mapURL = MADCLIColumnMapURLForGeneration(manifest, document, generation);
	if (mapURL == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
										   @"No retained map names that generation.", @"result", nil, nil);
		return NO;
	}
	if (![document respondsToSelector: @selector(loadResultFromColumnMapURL:error:)] ||
		![document respondsToSelector: @selector(installResult:forQueryIdentifier:isRoot:error:)]) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"Pinned generations need the headless document; use the native, Linux or Windows build.",
										   @"result", nil, nil);
		return NO;
	}
	MADHeadlessDocument *headless = (MADHeadlessDocument *)document;
	int64_t queryIdentifier = MADCLIQueryIdentifierForGeneration(manifest, generation);
	MADDataResult *result = [headless loadResultFromColumnMapURL: mapURL error: error];
	if (result == nil) return NO;
	return [headless installResult: result
			   forQueryIdentifier: queryIdentifier
						   isRoot: queryIdentifier == 0
							error: error];
}

NSDate *MADCLIManifestPublishedAt(NSDictionary *manifest) {
	NSString *value = manifest[@"publishedAt"];
	if (![value isKindOfClass: [NSString class]]) return nil;
	return [MADCLIIsoFormatter() dateFromString: value];
}
