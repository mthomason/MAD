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

static NSString *const MADCLIManifestFileName = @"generation.json";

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
	NSData *data = [NSData dataWithContentsOfURL: documentURL];
	if (data == nil) return nil;
	return [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]];
}

static BOOL MADCLICopyRetainedMap(MADDataResult *result, NSURL *cacheDirectory, NSString *generation, NSError **error) {
	if (result == nil || generation.length == 0) return YES;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *stable = result.columnMapURL;
	NSURL *retained = [cacheDirectory URLByAppendingPathComponent:
					   [generation stringByAppendingPathExtension: @"mdcache"]];
	if ([fileManager fileExistsAtPath: retained.path]) return YES;

	NSDictionary *plist = [NSDictionary dictionaryWithContentsOfURL: stable];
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
	return [fileManager copyItemAtURL: stable toURL: retained error: error];
}

BOOL MADCLIWriteGenerationManifest(id<MADDocumentDataProtocol> document, NSError **error) {
	MADDataResult *root = document.currentResult;
	if (root == nil || root.identifier.length == 0) return YES;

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

	NSMutableArray *sources = [NSMutableArray array];
	for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
		[sources addObject: MADCLIEndpointObjectForDatabase(database)];
	}

	NSString *publishedAt = [MADCLIIsoFormatter() stringFromDate: [NSDate date]];
	NSString *fingerprint = MADCLIDocumentFingerprint(MADCLIDocumentURL(document), error);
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
	NSData *data = MADCLIJSONData(manifest, error);
	if (data == nil) return NO;
	return [data writeToURL: MADCLIManifestURL(document) options: NSDataWritingAtomic error: error];
}

NSDictionary *MADCLIReadGenerationManifest(id<MADDocumentDataProtocol> document, NSError **error) {
	NSData *data = [NSData dataWithContentsOfURL: MADCLIManifestURL(document)];
	if (data == nil) return nil;
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: error];
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   @"The generation manifest is malformed; refresh the document.",
										   @"result", nil, nil);
		return nil;
	}
	if ([object[@"version"] integerValue] != 1) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
										   @"The generation manifest has an unknown version; refresh the document.",
										   @"result", nil, nil);
		return nil;
	}
	return object;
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
