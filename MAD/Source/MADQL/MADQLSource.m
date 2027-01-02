//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLSource.m
//  MAD
//

#import "MADQLSource.h"
#import "MADQLError.h"
#import "MADQLProgram.h"

#include <stdatomic.h>

#import <Foundation/NSData.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>

@interface MADQLSourceDescriptor ()
@property (nonatomic, copy) NSString *transportCAAnchorSha256;
@end

@implementation MADQLSourceDescriptor

@synthesize transportCAAnchorSha256 = _transportCAAnchorSha256;

- (instancetype)initWithLogicalName:(NSString *)logicalName
						  driverToken:(NSString *)driverToken
								 host:(NSString *)host
								 port:(NSInteger)port
							 database:(NSString *)database
							 instance:(NSString *)instance
							 filePath:(NSString *)filePath {
	BOOL sqlite = [driverToken isEqualToString: @"sqlite3"];
	return [self initWithLogicalName: logicalName driverToken: driverToken host: host port: port
							database: database instance: instance filePath: filePath
					   transportMode: sqlite ? @"plaintext" : @"verify-full"
						  serverName: host trustPolicy: @"system" caPath: nil];
}

- (instancetype)initWithLogicalName:(NSString *)logicalName
						  driverToken:(NSString *)driverToken
								 host:(NSString *)host
								 port:(NSInteger)port
							 database:(NSString *)database
							 instance:(NSString *)instance
							 filePath:(NSString *)filePath
						transportMode:(NSString *)transportMode
						   serverName:(NSString *)serverName
						  trustPolicy:(NSString *)trustPolicy
							   caPath:(NSString *)caPath {
	if (self = [super init]) {
		_logicalName = [logicalName copy];
		_driverToken = [driverToken copy];
		_host = [host copy];
		_port = port;
		_database = [database copy];
		_instance = [instance copy];
		_filePath = [filePath copy];
		BOOL sqlite = [driverToken isEqualToString: @"sqlite3"];
		_transportMode = [(transportMode ?: (sqlite ? @"plaintext" : @"verify-full")) copy];
		_transportServerName = [(serverName ?: host) copy];
		_transportTrustPolicy = [(trustPolicy ?: @"system") copy];
		_transportCAPath = [caPath copy];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (NSString *)transportCAAnchorSha256 {
	if (_transportCAPath.length == 0) return nil;
	if (_transportCAAnchorSha256 == nil) {
		NSData *data = MADFileSystemReadDataAtPath(_transportCAPath, NULL);
		if (data == nil) return nil;
		_transportCAAnchorSha256 = [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]];
	}
	return _transportCAAnchorSha256;
}

- (MADQLDriverFamily)family {
	if ([self.driverToken isEqualToString: @"sqlite3"]) return MADQLDriverFamilySQLite;
	if ([self.driverToken isEqualToString: @"mysql"]) return MADQLDriverFamilyMySQL;
	if ([self.driverToken isEqualToString: @"postgres"]) return MADQLDriverFamilyPostgres;
	return MADQLDriverFamilySQLServer;
}

- (BOOL)isSQLite { return self.family == MADQLDriverFamilySQLite; }
- (BOOL)requiresCredentials { return !self.isSQLite; }

+ (NSString *)canonicalDriverTokenForToken:(NSString *)token {
	if (token.length == 0) return nil;
	NSString *lower = token.lowercaseString;
	if ([lower isEqualToString: @"sqlite3"] || [lower isEqualToString: @"sqlite 3"] ||
		[lower isEqualToString: @"sqlite"]) return @"sqlite3";
	if ([lower isEqualToString: @"mysql"]) return @"mysql";
	if ([lower isEqualToString: @"postgres"] || [lower isEqualToString: @"postgresql"]) return @"postgres";
	if ([lower isEqualToString: @"sqlserver"] || [lower isEqualToString: @"tds"] ||
		[lower isEqualToString: @"sql server"]) return @"sqlserver";
	return nil;
}

+ (NSInteger)defaultPortForDriverToken:(NSString *)driverToken {
	if ([driverToken isEqualToString: @"mysql"]) return 3306;
	if ([driverToken isEqualToString: @"postgres"]) return 5432;
	if ([driverToken isEqualToString: @"sqlserver"]) return 1433;
	return 0;
}

+ (instancetype)descriptorWithLogicalName:(NSString *)name
							   dictionary:(NSDictionary *)dictionary
								  baseURL:(NSURL *)baseURL
									error:(NSError **)error {
	if (name.length == 0 || ![dictionary isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   @"A source binding needs a name and an object.",
										   @"bind", name, nil);
		return nil;
	}

	NSError *validationError = nil;
	if (!MADQLValidateBindingsDictionary(@{ name: dictionary }, &validationError)) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   validationError.localizedDescription ?: @"The source binding is malformed.",
										   @"bind", name, nil);
		return nil;
	}

	NSString *token = [self canonicalDriverTokenForToken: dictionary[@"driver"]];
	if (token == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   [NSString stringWithFormat: @"The source '%@' names an unsupported driver.", name],
										   @"bind", name, nil);
		return nil;
	}

	if ([token isEqualToString: @"sqlite3"]) {
		NSString *file = dictionary[@"file"];
		if (![file isKindOfClass: [NSString class]] || file.length == 0) {
			if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
											   [NSString stringWithFormat: @"The SQLite source '%@' needs a file.", name],
											   @"bind", name, nil);
			return nil;
		}
		NSString *path = file;
		if (!path.isAbsolutePath && baseURL != nil) {
			path = [[baseURL URLByDeletingLastPathComponent] URLByAppendingPathComponent: path].path;
		}
		path = path.stringByStandardizingPath;
		return [[self alloc] initWithLogicalName: name
									driverToken: token
										   host: nil
										   port: 0
									   database: nil
									   instance: nil
									   filePath: path];
	}

	NSString *host = dictionary[@"host"];
	host = [host stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (host.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   [NSString stringWithFormat: @"The source '%@' needs a host.", name],
										   @"bind", name, nil);
		return nil;
	}
	// DNS names are compared case-insensitively; an IPv6 literal keeps its spelling.
	if ([host rangeOfString: @":"].location == NSNotFound) host = host.lowercaseString;

	NSInteger port = [dictionary[@"port"] integerValue];
	if (port <= 0) port = [self defaultPortForDriverToken: token];
	if (port <= 0 || port > 65535) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   [NSString stringWithFormat: @"The source '%@' has an invalid port.", name],
										   @"bind", name, nil);
		return nil;
	}

	NSString *database = dictionary[@"database"];
	if (![database isKindOfClass: [NSString class]] || database.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   [NSString stringWithFormat: @"The source '%@' needs a database.", name],
										   @"bind", name, nil);
		return nil;
	}

	NSString *instance = dictionary[@"instance"];
	if (instance == nil) instance = dictionary[@"server"];
	if (![instance isKindOfClass: [NSString class]]) instance = nil;
	if (instance.length > 0) {
		instance = [instance stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
	}
	if (![token isEqualToString: @"sqlserver"]) instance = nil;

	NSString *transport = [(NSString *)(dictionary[@"transport"] ?: dictionary[@"transportMode"]) lowercaseString];
	if (transport.length == 0) transport = @"verify-full";
	NSString *serverName = dictionary[@"serverName"];
	if (serverName.length == 0) serverName = host;
	NSString *trust = dictionary[@"trust"] ?: dictionary[@"trustPolicy"] ?: @"system";
	NSString *caPath = dictionary[@"ca"] ?: dictionary[@"caFile"];
	if (![caPath isKindOfClass: [NSString class]] || caPath.length == 0) {
		caPath = nil;
	} else if (![caPath isAbsolutePath]) {
		// A portable path is relative to the file that named it, never to the
		// process's working directory (the same rule SQLite paths follow).
		NSURL *base = baseURL.URLByDeletingLastPathComponent;
		if (base != nil) {
			caPath = [base.path stringByAppendingPathComponent: caPath].stringByStandardizingPath;
		}
	}
	return [[self alloc] initWithLogicalName: name
								driverToken: token
									   host: host
									   port: port
								   database: database
								   instance: instance
								   filePath: nil
							  transportMode: transport
								 serverName: serverName
								trustPolicy: trust
									 caPath: caPath];
}

- (NSDictionary *)portableDictionary {
	NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
	dictionary[@"driver"] = self.driverToken;
	if (self.isSQLite) {
		dictionary[@"file"] = self.filePath ?: @"";
		return dictionary;
	}
	dictionary[@"host"] = self.host ?: @"";
	dictionary[@"port"] = @(self.port);
	dictionary[@"database"] = self.database ?: @"";
	if (self.instance.length > 0) dictionary[@"instance"] = self.instance;
	return dictionary;
}

@end

#pragma mark - Catalog

@implementation MADQLFieldInfo
- (instancetype)initWithName:(NSString *)name typeName:(NSString *)typeName kind:(MADQueryValueKind)kind {
	if (self = [super init]) {
		_name = [name copy];
		_typeName = [typeName copy];
		_kind = kind;
	}
	return self;
}
@end

@implementation MADQLTableInfo
- (instancetype)initWithName:(NSString *)name fields:(NSArray<MADQLFieldInfo *> *)fields {
	if (self = [super init]) {
		_name = [name copy];
		_fields = [fields copy];
	}
	return self;
}
- (MADQLFieldInfo *)fieldNamed:(NSString *)name {
	for (MADQLFieldInfo *field in self.fields) {
		if ([field.name isEqualToString: name]) return field;
	}
	return nil;
}
@end

#pragma mark - Options

@implementation MADQLExecutionOptions {
	// Cooperative cancellation is a single monotonic 0 -> 1 latch shared by the
	// requesting thread (API caller or CLI SIGINT dispatch handler), execution
	// threads and the SQLite interrupt monitors.  Only 1 is ever stored, so
	// concurrent or repeated -cancel calls need no compare-exchange.  Release
	// on the store and acquire on the load order the cancelling thread's work
	// before any observer's cancellation decision; the latch itself publishes
	// no other executor state.
	_Atomic int32_t _cancelled;
}

- (instancetype)init {
	if (self = [super init]) {
		atomic_init(&_cancelled, 0);
		_maximumRows = 1000000;				// starting ceiling; tune per deployment
		_maximumBytes = 128ull * 1024 * 1024;
		_maximumTemporaryBytes = 512ull * 1024 * 1024;
		_timeout = 60.0;
	}
	return self;
}

- (void)cancel { atomic_store_explicit(&_cancelled, 1, memory_order_release); }
- (BOOL)cancelled { return atomic_load_explicit(&_cancelled, memory_order_acquire) != 0; }

@end
