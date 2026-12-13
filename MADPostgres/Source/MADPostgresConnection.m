//
//  MADPostgresConnection.m
//  MADPostgres
//
//  Created by Michael Thomason on 10/28/26.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADPostgresConnection.h"
#import "MADDatabaseConnectionPostgres.h"

#import <Foundation/NSDictionary.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <string.h>

static NSString * const MADPostgresErrorDomain = @"MADDatabasePostgres";

@interface MADPostgresConnection ()

@property (nonatomic, readwrite, nullable) PGconn *pgConn;
@property (nonatomic, readwrite, copy, nullable) NSString *errorMessage;

@end

@implementation MADPostgresConnection

- (void)dealloc {
	[self disconnect];
}

- (BOOL)isConnected {
	return (_pgConn != NULL && PQstatus(_pgConn) == CONNECTION_OK);
}

- (BOOL)connectWithHost:(NSString *)host
				   port:(int32_t)port
				   user:(NSString *)user
			   password:(nullable NSString *)password
			   database:(NSString *)database
				  error:(NSError *_Nullable __autoreleasing *_Nullable)error {
	return [self connectWithHost:host port:port user:user password:password database:database
						sslMode:nil sslRootCert:nil serverName:nil error:error];
}

- (BOOL)connectWithHost:(NSString *)host
				   port:(int32_t)port
				   user:(NSString *)user
			   password:(nullable NSString *)password
			   database:(NSString *)database
				sslMode:(nullable NSString *)sslMode
			 sslRootCert:(nullable NSString *)sslRootCert
			 serverName:(nullable NSString *)serverName
				  error:(NSError *_Nullable __autoreleasing *_Nullable)error {
	[self disconnect];

	NSString *certificateHost = serverName.length > 0 ? serverName : host;
	if (serverName.length > 0 && ![serverName.lowercaseString isEqualToString: host.lowercaseString]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADPostgresErrorDomain code:1003 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"PostgreSQL transport configuration is unsupported.", @"Error when a verified server name differs from the connection host."),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"The libpq endpoint cannot verify a server name that differs from its host without a separate address.", @"Transport failure when the verified server name is not the connection host."),
				MADDatabaseTransportUnsupportedErrorKey : @YES,
				@"PostgresHostnameKey" : host ?: @"" }];
		}
		return NO;
	}

	int32_t resolvedPort = port > 0 ? port : DEFAULT_POSTGRES_PORT;
	NSString *portString = [[NSString alloc] initWithFormat:@"%d", (int)resolvedPort];
	NSString *mode = sslMode.lowercaseString ?: @"prefer";
	NSString *libpqMode = mode;
	if ([mode isEqualToString:@"plaintext"]) libpqMode = @"disable";
	const char *cHost = (certificateHost ?: @"").UTF8String;
	const char *cPort = portString.UTF8String;
	const char *cUser = (user ?: @"").UTF8String;
	const char *cPassword = (password ?: @"").UTF8String;
	const char *cDatabase = (database ?: @"").UTF8String;
	const char *cSSLMode = libpqMode.UTF8String;
	const char *cRootCert = sslRootCert.length > 0 ? sslRootCert.UTF8String : NULL;

	const char *keywords[12];
	const char *values[12];
	NSUInteger index = 0;
	keywords[index] = "host"; values[index++] = cHost;
	keywords[index] = "port"; values[index++] = cPort;
	keywords[index] = "dbname"; values[index++] = cDatabase;
	keywords[index] = "user"; values[index++] = cUser;
	keywords[index] = "password"; values[index++] = cPassword;
	keywords[index] = "connect_timeout"; values[index++] = "5";
	keywords[index] = "client_encoding"; values[index++] = "UTF8";
	keywords[index] = "application_name"; values[index++] = "mad";
	keywords[index] = "sslmode"; values[index++] = cSSLMode;
	if (cRootCert != NULL) {
		keywords[index] = "sslrootcert"; values[index++] = cRootCert;
	}
	keywords[index] = NULL; values[index] = NULL;

	_pgConn = PQconnectdbParams(keywords, values, 0);
	if (_pgConn == NULL || PQstatus(_pgConn) != CONNECTION_OK) {
		const char *rawErr = _pgConn != NULL ? PQerrorMessage(_pgConn) : "PQconnectdbParams returned NULL";
		NSString *msg = (rawErr != NULL && rawErr[0] != '\0')
			? [[NSString alloc] initWithUTF8String:rawErr]
			: NSLocalizedString(@"PostgreSQL connection failed.", @"Error when a PostgreSQL connection attempt fails.");
		if (msg == nil) {
			msg = NSLocalizedString(@"PostgreSQL connection failed.", @"Error when a PostgreSQL connection attempt fails.");
		}
		self.errorMessage = msg;
		if (_pgConn != NULL) {
			PQfinish(_pgConn);
			_pgConn = NULL;
		}
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADPostgresErrorDomain
										 code:1002
									 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"PostgreSQL connection failed.", @"Error when a PostgreSQL connection attempt fails."),
				NSLocalizedFailureReasonErrorKey : msg,
				@"PostgresHostnameKey" : host ?: @"",
				@"PostgresDatabaseKey" : database ?: @"",
			}];
		}
		return NO;
	}

	self.errorMessage = nil;
	return YES;
}

- (void)disconnect {
	if (_pgConn != NULL) {
		PQfinish(_pgConn);
		_pgConn = NULL;
	}
}

- (nullable NSString *)escapeLiteral:(nullable NSString *)literal {
	if (![self isConnected] || literal == nil) return nil;
	const char *utf8 = literal.UTF8String;
	if (utf8 == NULL) return nil;
	char *escaped = PQescapeLiteral(_pgConn, utf8, strlen(utf8));
	if (escaped == NULL) return nil;
	NSString *result = [[NSString alloc] initWithUTF8String:escaped];
	PQfreemem(escaped);
	return result;
}

- (nullable NSString *)escapeIdentifier:(nullable NSString *)identifier {
	if (![self isConnected] || identifier == nil) return nil;
	const char *utf8 = identifier.UTF8String;
	if (utf8 == NULL) return nil;
	char *escaped = PQescapeIdentifier(_pgConn, utf8, strlen(utf8));
	if (escaped == NULL) return nil;
	NSString *result = [[NSString alloc] initWithUTF8String:escaped];
	PQfreemem(escaped);
	return result;
}

- (NSString *)description {
	const char *cHost = _pgConn != NULL ? PQhost(_pgConn) : NULL;
	const char *cPort = _pgConn != NULL ? PQport(_pgConn) : NULL;
	const char *cDb = _pgConn != NULL ? PQdb(_pgConn) : NULL;
	NSString *host = (cHost != NULL && cHost[0] != '\0') ? @(cHost) : @"";
	NSString *port = (cPort != NULL && cPort[0] != '\0') ? @(cPort) : @"";
	NSString *db = (cDb != NULL && cDb[0] != '\0') ? @(cDb) : @"";
	return [NSString stringWithFormat:@"<%@: %p; host = %@:%@; database = %@; connected = %@>",
			NSStringFromClass([self class]),
			self,
			host,
			port,
			db,
			[self isConnected] ? @"YES" : @"NO"];
}

@end
