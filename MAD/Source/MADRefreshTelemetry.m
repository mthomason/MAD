//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADRefreshTelemetry.m
//  MAD
//
//  See MADRefreshTelemetry.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADRefreshTelemetry.h"
#import "MADPublication.h"

#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDateFormatter.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSLocale.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSOrderedSet.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>
#import <Foundation/NSTimeZone.h>
#import <Foundation/NSURL.h>

#import <dispatch/dispatch.h>
#include <math.h>

static NSString *MADRefreshTelemetryFileSuffix(void) {
	NSString *example = [MADURLFactory resultTelemetryFileNameWithGeneration:@"x"];
	return [example substringFromIndex:1];
}

static NSString *MADRefreshTelemetryDriverToken(MADDatabaseType type) {
	switch (type) {
		case MADDatabaseTypeSqlite3: return @"sqlite3";
		case MADDatabaseTypeMySQL: return @"mysql";
		case MADDatabaseTypePostgres: return @"postgres";
		case MADDatabaseTypeTDS: return @"sqlserver";
		default: return @"unknown";
	}
}

static NSString *MADRefreshTelemetryDriverDisplayName(NSString *driver) {
	if ([driver isEqualToString: @"mysql"]) return @"MySQL";
	if ([driver isEqualToString: @"postgres"]) return @"PostgreSQL";
	if ([driver isEqualToString: @"sqlserver"]) return @"SQL Server";
	if ([driver isEqualToString: @"sqlite3"]) return @"SQLite";
	return driver;
}

static BOOL MADRefreshTelemetryStringIsSafeToken(NSString *token) {
	if (![token isKindOfClass: [NSString class]] || token.length == 0 || token.length > 160) return NO;
	NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
		@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"];
	return [token rangeOfCharacterFromSet: [allowed invertedSet]].location == NSNotFound;
}

static NSDateFormatter *MADRefreshTelemetryDateFormatter(void) {
	NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
	formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
	formatter.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
	formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	return formatter;
}

#pragma mark - Identity

@implementation MADRefreshDatabaseIdentity

- (instancetype)initWithKind:(MADRefreshDatabaseKind)kind
					  driver:(NSString *)driver
						host:(NSString *)host
						port:(NSInteger)port
				databaseName:(NSString *)databaseName
					filePath:(NSString *)filePath {
	if (self = [super init]) {
		_kind = kind;
		_driver = [driver copy] ?: @"";
		_host = [host copy];
		_port = port;
		_databaseName = [databaseName copy];
		_filePath = [filePath copy];
		if (kind == MADRefreshDatabaseKindSQLiteFile) {
			NSString *path = _filePath ?: @"";
			_canonicalKey = [@"sqlite3:file:" stringByAppendingString: path];
			NSString *name = path.lastPathComponent;
			_summary = name.length > 0 ? [NSString stringWithFormat: @"SQLite %@", name] : @"SQLite";
		} else {
			NSString *endpoint = (_host.length > 0 ? _host : @"").lowercaseString;
			NSString *database = _databaseName ?: @"";
			_canonicalKey = [[NSString alloc] initWithFormat: @"%@|%@|%ld|%@",
				_driver.lowercaseString, endpoint.lowercaseString, (long)_port, database];
			NSString *display = MADRefreshTelemetryDriverDisplayName(_driver);
			NSString *location = _port > 0
				? [[NSString alloc] initWithFormat: @"%@:%ld", endpoint, (long)_port]
				: endpoint;
			_summary = database.length > 0
				? [NSString stringWithFormat: @"%@ %@ / %@", display, location, database]
				: [NSString stringWithFormat: @"%@ %@", display, location];
		}
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (BOOL)isEqual:(id)object {
	if (object == self) return YES;
	if (![object isKindOfClass: [MADRefreshDatabaseIdentity class]]) return NO;
	MADRefreshDatabaseIdentity *other = object;
	return [self.canonicalKey isEqualToString: other.canonicalKey];
}

- (NSUInteger)hash {
	return self.canonicalKey.hash;
}

@end

MADRefreshDatabaseIdentity * _Nullable MADRefreshDatabaseIdentityForConnection(MADDatabaseConnection * _Nullable connection) {
	if (connection == nil) return nil;
	MADDatabaseType type = connection.databaseType;
	if (type == MADDatabaseTypeSqlite3) {
		NSString *path = nil;
		if ([connection conformsToProtocol: @protocol(MADDatabaseConnectionsPropertiesURL)]) {
			NSURL *url = ((id <MADDatabaseConnectionsPropertiesURL>)connection).databaseUrl;
			path = url.URLByStandardizingPath.path ?: url.path;
		}
		if (path.length == 0) {
			return nil;
		}
		return [[MADRefreshDatabaseIdentity alloc] initWithKind: MADRefreshDatabaseKindSQLiteFile
														 driver:@"sqlite3"
														   host:nil
														   port:0
												   databaseName:nil
													   filePath:path];
	}
	if (type != MADDatabaseTypeMySQL && type != MADDatabaseTypePostgres && type != MADDatabaseTypeTDS) {
		return nil;
	}
	NSString *host = nil;
	NSString *server = nil;
	NSString *database = nil;
	NSInteger port = 0;
	if ([connection conformsToProtocol: @protocol(MADConnectionsPropertiesProtocol)]) {
		id <MADConnectionsPropertiesProtocol> properties = (id <MADConnectionsPropertiesProtocol>)connection;
		if ([properties respondsToSelector: @selector(host)]) host = properties.host;
		if ([properties respondsToSelector: @selector(server)]) server = properties.server;
		if ([properties respondsToSelector: @selector(database)]) database = properties.database;
		if ([properties respondsToSelector: @selector(port)]) port = properties.port;
	}
	NSString *endpoint = host.length > 0 ? host : server;
	if (endpoint.length == 0 && database.length == 0) return nil;
	return [[MADRefreshDatabaseIdentity alloc] initWithKind: MADRefreshDatabaseKindNetwork
													 driver: MADRefreshTelemetryDriverToken(type)
													   host: endpoint
													   port: port
											   databaseName: database
												   filePath:nil];
}

#pragma mark - Telemetry

@interface MADRefreshTelemetry ()
@property (nonatomic, readwrite, copy) NSString *generationIdentifier;
@property (nonatomic, readwrite, strong, nullable) NSDate *publishedAt;
@property (nonatomic, readwrite) BOOL fullRefresh;
@property (nonatomic, readwrite, copy) NSArray<MADRefreshDatabaseIdentity *> *databasesQueried;
@property (nonatomic, readwrite) unsigned long long rowsReceived;
@property (nonatomic, readwrite) BOOL timingAvailable;
@property (nonatomic, readwrite) NSTimeInterval sourceExecutionSeconds;
@property (nonatomic, readwrite) NSTimeInterval localCompositionSeconds;
@property (nonatomic, readwrite) NSTimeInterval totalRefreshSeconds;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *nodeGenerationIdentifiers;
@end

@implementation MADRefreshTelemetry

- (NSUInteger)liveDatabasesQueried {
	return self.databasesQueried.count;
}

- (NSUInteger)networkDatabasesQueried {
	NSUInteger count = 0;
	for (MADRefreshDatabaseIdentity *identity in self.databasesQueried) {
		if (identity.kind == MADRefreshDatabaseKindNetwork) count++;
	}
	return count;
}

- (NSUInteger)sqliteFilesQueried {
	return self.liveDatabasesQueried - self.networkDatabasesQueried;
}

- (id)copyWithZone:(NSZone *)zone {
	MADRefreshTelemetry *copy = [[MADRefreshTelemetry allocWithZone: zone] init];
	copy.generationIdentifier = self.generationIdentifier;
	copy.publishedAt = self.publishedAt;
	copy.fullRefresh = self.fullRefresh;
	copy.databasesQueried = self.databasesQueried;
	copy.rowsReceived = self.rowsReceived;
	copy.timingAvailable = self.timingAvailable;
	copy.sourceExecutionSeconds = self.sourceExecutionSeconds;
	copy.localCompositionSeconds = self.localCompositionSeconds;
	copy.totalRefreshSeconds = self.totalRefreshSeconds;
	copy.nodeGenerationIdentifiers = self.nodeGenerationIdentifiers ?: @[];
	return copy;
}

- (instancetype)telemetryBySettingPublishedAt:(NSDate *)publishedAt {
	MADRefreshTelemetry *copy = [self copy];
	copy.publishedAt = [publishedAt copy];
	return copy;
}

- (instancetype)telemetryBySettingNodeGenerationIdentifiers:(NSArray<NSString *> *)identifiers {
	MADRefreshTelemetry *copy = [self copy];
	copy.nodeGenerationIdentifiers = [identifiers copy] ?: @[];
	return copy;
}

@end

@interface MADRefreshTelemetryBuilder ()
@property (nonatomic, strong) NSMutableOrderedSet<MADRefreshDatabaseIdentity *> *seenIdentities;
@end

@implementation MADRefreshTelemetryBuilder {
	NSString *_generationIdentifier;
	unsigned long long _rowsReceived;
	double _sourceSeconds;
	double _compositionSeconds;
	double _totalSeconds;
	BOOL _hasSourceTiming;
	BOOL _hasCompositionTiming;
	BOOL _hasTotalTiming;
}

- (instancetype)initWithGenerationIdentifier:(NSString *)generationIdentifier {
	if (self = [super init]) {
		_generationIdentifier = [generationIdentifier copy];
		_seenIdentities = [[NSMutableOrderedSet alloc] init];
	}
	return self;
}

- (void)setGenerationIdentifier:(NSString *)generationIdentifier {
	_generationIdentifier = [generationIdentifier copy];
}

- (void)recordDatabaseQueried:(MADRefreshDatabaseIdentity *)identity {
	if (identity == nil) return;
	// NSMutableOrderedSet skips an object equal to one already present; the
	// identity's equality is its canonical key, so multiple roles or queries on
	// one database collapse to one entry while different databases on one server
	// stay separate.
	[_seenIdentities addObject: identity];
}

- (void)addSourceRowsReceived:(unsigned long long)rows {
	_rowsReceived += rows;
}

- (void)addSourceExecutionSeconds:(NSTimeInterval)seconds {
	if (seconds < 0 || !isfinite(seconds)) return;
	_sourceSeconds += seconds;
	_hasSourceTiming = YES;
}

- (void)addLocalCompositionSeconds:(NSTimeInterval)seconds {
	if (seconds < 0 || !isfinite(seconds)) return;
	_compositionSeconds += seconds;
	_hasCompositionTiming = YES;
}

- (void)setTotalRefreshSeconds:(NSTimeInterval)seconds {
	if (seconds < 0 || !isfinite(seconds)) return;
	_totalSeconds = seconds;
	_hasTotalTiming = YES;
}

- (MADRefreshTelemetry *)telemetry {
	MADRefreshTelemetry *telemetry = [[MADRefreshTelemetry alloc] init];
	telemetry.generationIdentifier = _generationIdentifier ?: @"";
	telemetry.fullRefresh = YES;
	telemetry.databasesQueried = [_seenIdentities.array copy] ?: @[];
	telemetry.rowsReceived = _rowsReceived;
	telemetry.timingAvailable = (_hasSourceTiming || _hasCompositionTiming || _hasTotalTiming);
	telemetry.sourceExecutionSeconds = _sourceSeconds;
	telemetry.localCompositionSeconds = _compositionSeconds;
	telemetry.totalRefreshSeconds = _totalSeconds;
	telemetry.nodeGenerationIdentifiers = @[];
	return telemetry;
}

@end

#pragma mark - Sidecar

static NSURL *MADRefreshTelemetrySidecarURL(NSString *generationIdentifier, NSURL *cacheDirectory) {
	if (!MADRefreshTelemetryStringIsSafeToken(generationIdentifier) || cacheDirectory == nil) return nil;
	NSString *name = [MADURLFactory resultTelemetryFileNameWithGeneration:generationIdentifier];
	return [cacheDirectory URLByAppendingPathComponent: name isDirectory: NO];
}

BOOL MADRefreshTelemetryWriteSidecar(MADRefreshTelemetry *telemetry,
									 NSURL *cacheDirectory,
									 NSError * _Nullable __autoreleasing * _Nullable error) {
	if (telemetry == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADRefreshTelemetry" code: 1
											userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"No refresh telemetry to persist.", @"Error when a telemetry sidecar write is requested without telemetry.") }];
		return NO;
	}
	NSURL *url = MADRefreshTelemetrySidecarURL(telemetry.generationIdentifier, cacheDirectory);
	if (url == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADRefreshTelemetry" code: 2
											userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The generation token cannot name a telemetry sidecar.", @"Error when a generation identifier is not a safe sidecar filename token.") }];
		return NO;
	}
	NSMutableArray *databases = [NSMutableArray arrayWithCapacity: telemetry.databasesQueried.count];
	for (MADRefreshDatabaseIdentity *identity in telemetry.databasesQueried) {
		[databases addObject: @{
			@"kind": identity.kind == MADRefreshDatabaseKindSQLiteFile ? @"sqliteFile" : @"network",
			@"driver": identity.driver ?: @"",
			@"host": identity.host ?: [NSNull null],
			@"port": @(identity.port),
			@"database": identity.databaseName ?: [NSNull null],
			@"filePath": identity.filePath ?: [NSNull null],
			@"canonicalKey": identity.canonicalKey ?: @"",
			@"summary": identity.summary ?: @"",
		}];
	}
	NSString *publishedAt = telemetry.publishedAt != nil
		? [MADRefreshTelemetryDateFormatter() stringFromDate: telemetry.publishedAt] : nil;
	NSDictionary *object = @{
		@"version": @1,
		@"generation": telemetry.generationIdentifier,
		@"publishedAt": publishedAt ?: [NSNull null],
		@"fullRefresh": @(telemetry.fullRefresh),
		@"databases": databases,
		@"rowsReceived": @(telemetry.rowsReceived),
		@"timingAvailable": @(telemetry.timingAvailable),
		@"sourceExecutionSeconds": @(telemetry.sourceExecutionSeconds),
		@"localCompositionSeconds": @(telemetry.localCompositionSeconds),
		@"totalRefreshSeconds": @(telemetry.totalRefreshSeconds),
		@"nodeGenerations": telemetry.nodeGenerationIdentifiers ?: @[],
	};
	NSData *data = [NSJSONSerialization dataWithJSONObject: object options: 0 error: error];
	if (data == nil) return NO;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory createIfMissing: YES error: error]) return NO;
	if (![MADPrivateStorage writePrivateData: data toURL: url error: error]) return NO;
	return YES;
}

static NSString * _Nullable MADRefreshTelemetryString(NSDictionary *dictionary, NSString *key) {
	id value = dictionary[key];
	return [value isKindOfClass: [NSString class]] ? value : nil;
}

static BOOL MADRefreshTelemetryNumber(NSDictionary *dictionary, NSString *key, NSNumber **outValue) {
	id value = dictionary[key];
	if (![value isKindOfClass: [NSNumber class]]) return NO;
	if (outValue != NULL) *outValue = value;
	return YES;
}

MADRefreshTelemetry * _Nullable MADRefreshTelemetryReadSidecar(NSString *generationIdentifier, NSURL *cacheDirectory) {
	NSURL *url = MADRefreshTelemetrySidecarURL(generationIdentifier, cacheDirectory);
	if (url == nil) return nil;
	if (![MADPrivateStorage prepareManagedFileAtURL: url createIfMissing: NO error: NULL]) return nil;
	NSData *data = MADFileSystemReadDataAtPath(url.path, NULL);
	if (data == nil) return nil;
	id parsed = nil;
	@try {
		parsed = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	} @catch (__unused NSException *exception) {
		parsed = nil;
	}
	if (![parsed isKindOfClass: [NSDictionary class]]) return nil;
	NSDictionary *object = parsed;
	NSNumber *version = nil;
	if (!MADRefreshTelemetryNumber(object, @"version", &version) || version.integerValue != 1) return nil;
	NSString *generation = MADRefreshTelemetryString(object, @"generation");
	if (![generation isEqualToString: generationIdentifier]) return nil;
	NSNumber *fullRefresh = nil;
	NSNumber *rowsReceived = nil;
	if (!MADRefreshTelemetryNumber(object, @"fullRefresh", &fullRefresh)) return nil;
	if (!MADRefreshTelemetryNumber(object, @"rowsReceived", &rowsReceived) || rowsReceived.longLongValue < 0) return nil;
	NSArray *databaseObjects = object[@"databases"];
	if (![databaseObjects isKindOfClass: [NSArray class]]) return nil;
	NSMutableArray<MADRefreshDatabaseIdentity *> *identities = [NSMutableArray arrayWithCapacity: databaseObjects.count];
	for (id entry in databaseObjects) {
		if (![entry isKindOfClass: [NSDictionary class]]) return nil;
		NSDictionary *database = entry;
		NSString *kind = MADRefreshTelemetryString(database, @"kind");
		NSString *driver = MADRefreshTelemetryString(database, @"driver");
		NSNumber *port = nil;
		if (![kind isKindOfClass: [NSString class]] || ![driver isKindOfClass: [NSString class]]) return nil;
		if (!MADRefreshTelemetryNumber(database, @"port", &port)) return nil;
		id host = database[@"host"];
		id name = database[@"database"];
		id filePath = database[@"filePath"];
		if (host != nil && ![host isKindOfClass: [NSNull class]] && ![host isKindOfClass: [NSString class]]) return nil;
		if (name != nil && ![name isKindOfClass: [NSNull class]] && ![name isKindOfClass: [NSString class]]) return nil;
		if (filePath != nil && ![filePath isKindOfClass: [NSNull class]] && ![filePath isKindOfClass: [NSString class]]) return nil;
		MADRefreshDatabaseKind databaseKind;
		if ([kind isEqualToString: @"sqliteFile"]) databaseKind = MADRefreshDatabaseKindSQLiteFile;
		else if ([kind isEqualToString: @"network"]) databaseKind = MADRefreshDatabaseKindNetwork;
		else return nil;
		[identities addObject: [[MADRefreshDatabaseIdentity alloc]
			initWithKind: databaseKind
				  driver: driver
					host: [host isKindOfClass: [NSString class]] ? host : nil
					port: port.integerValue
			databaseName: [name isKindOfClass: [NSString class]] ? name : nil
				filePath: [filePath isKindOfClass: [NSString class]] ? filePath : nil]];
	}
	id nodeGenerationsValue = object[@"nodeGenerations"];
	NSMutableArray<NSString *> *nodeGenerations = [NSMutableArray array];
	if (nodeGenerationsValue != nil) {
		if (![nodeGenerationsValue isKindOfClass: [NSArray class]]) return nil;
		for (id nodeValue in nodeGenerationsValue) {
			if (![nodeValue isKindOfClass: [NSString class]] ||
				!MADRefreshTelemetryStringIsSafeToken((NSString *)nodeValue)) {
				return nil;
			}
			[nodeGenerations addObject: (NSString *)nodeValue];
		}
	}
	NSDate *publishedAt = nil;
	id publishedValue = object[@"publishedAt"];
	if ([publishedValue isKindOfClass: [NSString class]]) {
		publishedAt = [MADRefreshTelemetryDateFormatter() dateFromString: publishedValue];
		if (publishedAt == nil) return nil;
	} else if (publishedValue != nil && ![publishedValue isKindOfClass: [NSNull class]]) {
		return nil;
	}
	NSNumber *timingAvailable = nil;
	NSNumber *sourceSeconds = nil;
	NSNumber *compositionSeconds = nil;
	NSNumber *totalSeconds = nil;
	if (!MADRefreshTelemetryNumber(object, @"timingAvailable", &timingAvailable)) return nil;
	if (!MADRefreshTelemetryNumber(object, @"sourceExecutionSeconds", &sourceSeconds)) return nil;
	if (!MADRefreshTelemetryNumber(object, @"localCompositionSeconds", &compositionSeconds)) return nil;
	if (!MADRefreshTelemetryNumber(object, @"totalRefreshSeconds", &totalSeconds)) return nil;
	MADRefreshTelemetry *telemetry = [[MADRefreshTelemetry alloc] init];
	telemetry.generationIdentifier = generation;
	telemetry.publishedAt = publishedAt;
	telemetry.fullRefresh = fullRefresh.boolValue;
	telemetry.databasesQueried = [identities copy];
	telemetry.rowsReceived = (unsigned long long)rowsReceived.longLongValue;
	telemetry.timingAvailable = timingAvailable.boolValue;
	telemetry.sourceExecutionSeconds = sourceSeconds.doubleValue;
	telemetry.localCompositionSeconds = compositionSeconds.doubleValue;
	telemetry.totalRefreshSeconds = totalSeconds.doubleValue;
	telemetry.nodeGenerationIdentifiers = [nodeGenerations copy];
	return telemetry;
}

MADRefreshTelemetry * _Nullable MADRefreshTelemetryReadSidecarForResult(NSString *resultIdentifier, NSURL *cacheDirectory) {
	if (!MADRefreshTelemetryStringIsSafeToken(resultIdentifier) || cacheDirectory == nil) return nil;
	NSURL *ownURL = MADRefreshTelemetrySidecarURL(resultIdentifier, cacheDirectory);
	if (ownURL != nil && MADFileSystemPathExists(ownURL.path, NULL)) {
		return MADRefreshTelemetryReadSidecar(resultIdentifier, cacheDirectory);
	}
	NSArray<NSString *> *names = MADFileSystemContentsOfDirectoryAtPath(cacheDirectory.path, NULL);
	NSArray<NSString *> *sorted = [names sortedArrayUsingSelector: @selector(compare:)];
	for (NSString *name in sorted) {
		NSString *telemetrySuffix = MADRefreshTelemetryFileSuffix();
		if (![name hasSuffix: telemetrySuffix]) continue;
		NSString *token = [name substringToIndex: name.length - telemetrySuffix.length];
		if (!MADRefreshTelemetryStringIsSafeToken(token)) continue;
		if ([token isEqualToString: resultIdentifier]) continue;
		MADRefreshTelemetry *telemetry = MADRefreshTelemetryReadSidecar(token, cacheDirectory);
		if (telemetry != nil &&
			[telemetry.nodeGenerationIdentifiers containsObject: resultIdentifier]) {
			return telemetry;
		}
	}
	return nil;
}

BOOL MADRefreshTelemetryRemoveSidecar(NSString *generationIdentifier, NSURL *cacheDirectory) {
	NSURL *url = MADRefreshTelemetrySidecarURL(generationIdentifier, cacheDirectory);
	if (url == nil) return NO;
	return MADFileSystemRemoveItemAtPath(url.path, NULL) ||
		!MADFileSystemPathExists(url.path, NULL);
}

static BOOL MADRefreshGenerationTokenIsUUID(NSString *token) {
	if (token.length != 36) return NO;
	const char *bytes = token.UTF8String;
	if (bytes == NULL) return NO;
	for (NSUInteger index = 0; index < 36; index++) {
		char c = bytes[index];
		if (index == 8 || index == 13 || index == 18 || index == 23) {
			if (c != '-') return NO;
			continue;
		}
		BOOL digit = c >= '0' && c <= '9';
		BOOL upper = c >= 'A' && c <= 'F';
		BOOL lower = c >= 'a' && c <= 'f';
		if (!digit && !upper && !lower) return NO;
	}
	return YES;
}

static NSString *MADRefreshGenerationTokenForFileName(NSString *name) {
	NSString *telemetrySuffix = MADRefreshTelemetryFileSuffix();
	if ([name hasSuffix: telemetrySuffix]) {
		return [name substringToIndex: name.length - telemetrySuffix.length];
	}
	// SQLite leaves -journal, -wal and -shm companions behind when a staged row
	// database is interrupted.  They belong to the same generation token and are
	// pruned with it once the generation is unreferenced.
	NSString *sidecarExample = [MADURLFactory resultDatabaseSidecarFileNamesWithGeneration:@"x"][0];
	NSString *sidecarSuffix = [sidecarExample substringFromIndex:1];
	NSString *sidecarRowExample = [MADURLFactory resultRowFileNameWithGeneration:@"x"];
	NSString *sidecarRowSuffix = [sidecarRowExample substringFromIndex:1];
	for (NSString *suffix in [MADURLFactory sqliteSidecarSuffixes]) {
		NSString *full = [sidecarRowSuffix stringByAppendingString:suffix];
		if ([name hasSuffix: full]) {
			return [name substringToIndex: name.length - full.length];
		}
	}
	(void)sidecarSuffix;
	NSString *rowSuffix = [[MADURLFactory resultRowFileNameWithGeneration:@"x"] substringFromIndex:1];
	NSString *mapSuffix = [[MADURLFactory resultColumnMapFileNameWithGeneration:@"x"] substringFromIndex:1];
	if ((name.length > rowSuffix.length && [name hasSuffix: rowSuffix]) ||
		(name.length > mapSuffix.length && [name hasSuffix: mapSuffix])) {
		return name.stringByDeletingPathExtension;
	}
	return nil;
}

static NSMutableDictionary<NSString *, NSNumber *> *MADRefreshProtectedGenerationCounts;
static NSObject *MADRefreshProtectedGenerationLock;

static void MADRefreshProtectedGenerationSetup(void) {
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		MADRefreshProtectedGenerationCounts = [NSMutableDictionary dictionary];
		MADRefreshProtectedGenerationLock = [[NSObject alloc] init];
	});
}

void MADRefreshRetainProtectedGeneration(NSString *identifier) {
	if (identifier.length == 0) return;
	MADRefreshProtectedGenerationSetup();
	@synchronized (MADRefreshProtectedGenerationLock) {
		NSNumber *count = MADRefreshProtectedGenerationCounts[identifier] ?: @0;
		MADRefreshProtectedGenerationCounts[identifier] = @(count.unsignedIntegerValue + 1);
	}
}

void MADRefreshReleaseProtectedGeneration(NSString *identifier) {
	if (identifier.length == 0) return;
	MADRefreshProtectedGenerationSetup();
	@synchronized (MADRefreshProtectedGenerationLock) {
		NSNumber *count = MADRefreshProtectedGenerationCounts[identifier];
		if (count == nil) return;
		if (count.unsignedIntegerValue <= 1) {
			[MADRefreshProtectedGenerationCounts removeObjectForKey: identifier];
		} else {
			MADRefreshProtectedGenerationCounts[identifier] = @(count.unsignedIntegerValue - 1);
		}
	}
}

NSSet<NSString *> *MADRefreshProtectedGenerationIdentifiers(void) {
	MADRefreshProtectedGenerationSetup();
	@synchronized (MADRefreshProtectedGenerationLock) {
		return [NSSet setWithArray: MADRefreshProtectedGenerationCounts.allKeys];
	}
}

void MADRefreshPruneSupersededGenerationFiles(NSURL *cacheDirectory, NSSet<NSString *> *protectedIdentifiers) {
	if (cacheDirectory == nil || protectedIdentifiers == nil) return;
	NSDictionary *currentManifest = nil;
	NSString *manifestPath = [cacheDirectory.path stringByAppendingPathComponent: [MADURLFactory publicationManifestFileName]];
	NSData *manifestData = MADFileSystemReadDataAtPath(manifestPath, NULL);
	if (manifestData.length > 0) {
		id parsed = nil;
		@try {
			parsed = [NSJSONSerialization JSONObjectWithData: manifestData options: 0 error: NULL];
		} @catch (__unused NSException *exception) {
			parsed = nil;
		}
		if ([parsed isKindOfClass: [NSDictionary class]]) currentManifest = parsed;
	}
	// The shared prune reads durable pins and staging leases under the shared
	// publication lock; a CLI/format marker no longer disables engine pruning.
	MADPublicationPruneCache(cacheDirectory, protectedIdentifiers, nil, currentManifest, nil, nil, NO);
}
