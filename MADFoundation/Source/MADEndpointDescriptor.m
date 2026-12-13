//
//  MADEndpointDescriptor.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADEndpointDescriptor.h>
#import <MADFoundation/MADSHA256.h>

#import <Foundation/NSCharacterSet.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSException.h>
#import <Foundation/NSData.h>
#import <Foundation/NSValue.h>

NSString * const MADEndpointErrorDomain = @"com.everydayapps.mad.endpoint";

NSString * const MADEndpointDriverSQLite3	= @"sqlite3";
NSString * const MADEndpointDriverMySQL		= @"mysql";
NSString * const MADEndpointDriverPostgres	= @"postgres";
NSString * const MADEndpointDriverSQLServer	= @"sqlserver";

NSString * const MADEndpointAuthPassword	= @"password";
NSString * const MADEndpointAuthNone		= @"none";

NSString * const MADEndpointTransportModeVerifyFull	= @"verify-full";
NSString * const MADEndpointTransportModeVerifyCA	= @"verify-ca";
NSString * const MADEndpointTransportModeRequire	= @"require";
NSString * const MADEndpointTransportModePrefer		= @"prefer";
NSString * const MADEndpointTransportModeAllow		= @"allow";
NSString * const MADEndpointTransportModeDisable	= @"disable";
NSString * const MADEndpointTransportModePlaintext	= @"plaintext";

NSString * const MADEndpointTrustPolicySystem	= @"system";
NSString * const MADEndpointTrustPolicyInsecure	= @"insecure";
NSString * const MADEndpointTrustPolicyPinned	= @"pinned";

NSString * const MADEndpointFieldErrorKey = @"MADEndpointField";
NSString * const MADEndpointValueErrorKey = @"MADEndpointValue";

#pragma mark - Errors

static NSError *MADEndpointError(MADEndpointErrorCode code, NSString *field, NSString *value, NSString *message) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (field.length > 0) {
		userInfo[MADEndpointFieldErrorKey] = field;
	}
	if (value.length > 0) {
		userInfo[MADEndpointValueErrorKey] = value;
	}
	return [NSError errorWithDomain:MADEndpointErrorDomain code:code userInfo:userInfo];
}

static NSError *MADEndpointFieldError(MADEndpointErrorCode code, NSString *field, NSString *value) {
	NSString *message = [NSString stringWithFormat:@"The endpoint field \"%@\" is not valid.", field];
	return MADEndpointError(code, field, value, message);
}

#pragma mark - String helpers

static NSString *MADTrimmedString(NSString *value) {
	return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL MADEqualStrings(NSString *left, NSString *right) {
	return left == right || [left isEqualToString:right];
}

static BOOL MADIsDecimalDigits(NSString *value) {
	if (value.length == 0) {
		return NO;
	}
	for (NSUInteger i = 0; i < value.length; i++) {
		unichar character = [value characterAtIndex:i];
		if (character < '0' || character > '9') {
			return NO;
		}
	}
	return YES;
}

static BOOL MADIsHexDigits(NSString *value) {
	if (value.length == 0 || value.length > 4) {
		return NO;
	}
	for (NSUInteger i = 0; i < value.length; i++) {
		unichar character = [value characterAtIndex:i];
		if ((character >= '0' && character <= '9')
			|| (character >= 'a' && character <= 'f')
			|| (character >= 'A' && character <= 'F')) {
			continue;
		}
		return NO;
	}
	return YES;
}

static BOOL MADValidateIPv4Tail(NSString *value) {
	NSArray<NSString *> *octets = [value componentsSeparatedByString:@"."];
	if (octets.count != 4) {
		return NO;
	}
	for (NSString *octet in octets) {
		if (!MADIsDecimalDigits(octet) || octet.length > 3) {
			return NO;
		}
		NSInteger number = octet.integerValue;
		if (number < 0 || number > 255) {
			return NO;
		}
	}
	return YES;
}

static BOOL MADValidateIPv6Address(NSString *address) {
	if ([address rangeOfString:@":::"].location != NSNotFound) {
		return NO;
	}
	NSArray<NSString *> *halves = [address componentsSeparatedByString:@"::"];
	if (halves.count > 2) {
		return NO;
	}
	NSMutableArray<NSString *> *groups = [NSMutableArray array];
	for (NSString *half in halves) {
		if (half.length == 0) {
			continue;
		}
		[groups addObjectsFromArray:[half componentsSeparatedByString:@":"]];
	}
	BOOL lastIsIPv4 = NO;
	for (NSUInteger i = 0; i < groups.count; i++) {
		NSString *group = groups[i];
		if (group.length == 0) {
			return NO;
		}
		if (i == groups.count - 1 && [group rangeOfString:@"."].location != NSNotFound) {
			if (!MADValidateIPv4Tail(group)) {
				return NO;
			}
			lastIsIPv4 = YES;
		} else if (!MADIsHexDigits(group)) {
			return NO;
		}
	}
	NSUInteger effectiveCount = groups.count + (lastIsIPv4 ? 1 : 0);
	if (halves.count == 2) {
		// "::" stands for at least one zero group.
		return effectiveCount <= 7;
	}
	return effectiveCount == 8;
}

static BOOL MADIsIPv6Zone(NSString *zone) {
	if (zone.length == 0 || zone.length > 64) {
		return NO;
	}
	for (NSUInteger i = 0; i < zone.length; i++) {
		unichar character = [zone characterAtIndex:i];
		if ((character >= '0' && character <= '9')
			|| (character >= 'a' && character <= 'z')
			|| (character >= 'A' && character <= 'Z')
			|| character == '_' || character == '-' || character == '.') {
			continue;
		}
		return NO;
	}
	return YES;
}

static BOOL MADValidateIPv6Literal(NSString *literal) {
	NSString *address = literal;
	NSRange percent = [literal rangeOfString:@"%"];
	if (percent.location != NSNotFound) {
		NSString *zone = [literal substringFromIndex:percent.location + 1];
		if (!MADIsIPv6Zone(zone)) {
			return NO;
		}
		address = [literal substringToIndex:percent.location];
	}
	if ([address rangeOfString:@":"].location == NSNotFound) {
		return NO;
	}
	return MADValidateIPv6Address(address);
}

/// Normalizes a host or TLS server name.  Returns nil on failure.  An empty
/// input returns the empty string; the caller decides whether that is legal.
static NSString *MADNormalizedHost(NSString *rawHost, NSString *field, NSError **error) {
	NSString *host = MADTrimmedString(rawHost ?: @"");
	if (host.length == 0) {
		return @"";
	}
	if (host.length > 255) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
		}
		return nil;
	}
	for (NSUInteger i = 0; i < host.length; i++) {
		unichar character = [host characterAtIndex:i];
		if (character < 0x21 || character > 0x7e) {
			// Whitespace, control characters and non-ASCII host names: an
			// internationalized name must arrive in its punycode spelling.
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
			}
			return nil;
		}
	}

	if ([host hasPrefix:@"["]) {
		if (![host hasSuffix:@"]"] || host.length <= 2) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
			}
			return nil;
		}
		NSString *inner = [host substringWithRange:NSMakeRange(1, host.length - 2)];
		if (!MADValidateIPv6Literal(inner)) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
			}
			return nil;
		}
		return [host lowercaseString];
	}

	if ([host rangeOfString:@":"].location != NSNotFound) {
		// A bare IPv6 literal; a host:port fragment has a single colon and is
		// rejected here.
		NSUInteger colonCount = 0;
		for (NSUInteger i = 0; i < host.length; i++) {
			if ([host characterAtIndex:i] == ':') {
				colonCount++;
			}
		}
		if (colonCount < 2 || !MADValidateIPv6Literal(host)) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
			}
			return nil;
		}
		return [host lowercaseString];
	}

	// DNS name or IPv4 literal.
	if ([host hasPrefix:@"."] || [host rangeOfString:@".."].location != NSNotFound) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
		}
		return nil;
	}
	BOOL trailingDot = [host hasSuffix:@"."];
	NSString *validated = trailingDot ? [host substringToIndex:host.length - 1] : host;
	NSArray<NSString *> *labels = [validated componentsSeparatedByString:@"."];
	BOOL allNumeric = YES;
	for (NSString *label in labels) {
		if (label.length == 0 || label.length > 63) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
			}
			return nil;
		}
		if (!MADIsDecimalDigits(label)) {
			allNumeric = NO;
		}
		if ([label hasPrefix:@"-"] || [label hasSuffix:@"-"]) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
			}
			return nil;
		}
		for (NSUInteger i = 0; i < label.length; i++) {
			unichar character = [label characterAtIndex:i];
			BOOL okay = (character >= '0' && character <= '9')
					 || (character >= 'a' && character <= 'z')
					 || (character >= 'A' && character <= 'Z')
					 || character == '-' || character == '_';
			if (!okay) {
				if (error) {
					*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
				}
				return nil;
			}
		}
	}
	if (allNumeric) {
		if (labels.count != 4 || trailingDot) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
			}
			return nil;
		}
		NSMutableArray<NSString *> *octets = [NSMutableArray arrayWithCapacity:4];
		for (NSString *label in labels) {
			if (label.length > 3) {
				if (error) {
					*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
				}
				return nil;
			}
			NSInteger value = label.integerValue;
			if (value < 0 || value > 255) {
				if (error) {
					*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, field, host);
				}
				return nil;
			}
			[octets addObject:[NSString stringWithFormat:@"%ld", (long)value]];
		}
		return [octets componentsJoinedByString:@"."];
	}
	return [host lowercaseString];
}

static NSString *MADNormalizedDriverToken(NSString *rawDriver) {
	NSString *compact = [MADTrimmedString(rawDriver) lowercaseString];
	compact = [compact stringByReplacingOccurrencesOfString:@" " withString:@""];
	compact = [compact stringByReplacingOccurrencesOfString:@"_" withString:@""];
	if ([compact isEqualToString:@"sqlite3"] || [compact isEqualToString:@"sqlite"]
		|| [compact isEqualToString:@"sqlite3.0"]) {
		return MADEndpointDriverSQLite3;
	}
	if ([compact isEqualToString:@"mysql"]) {
		return MADEndpointDriverMySQL;
	}
	if ([compact isEqualToString:@"postgres"] || [compact isEqualToString:@"postgresql"]) {
		return MADEndpointDriverPostgres;
	}
	if ([compact isEqualToString:@"sqlserver"] || [compact isEqualToString:@"tds"]
		|| [compact isEqualToString:@"mssql"]) {
		return MADEndpointDriverSQLServer;
	}
	return nil;
}

static NSInteger MADDefaultPortForDriver(NSString *driver) {
	if ([driver isEqualToString:MADEndpointDriverMySQL]) {
		return 3306;
	}
	if ([driver isEqualToString:MADEndpointDriverPostgres]) {
		return 5432;
	}
	if ([driver isEqualToString:MADEndpointDriverSQLServer]) {
		return 1433;
	}
	return 0;
}

static BOOL MADIsAbsolutePath(NSString *path) {
#if defined(_WIN32)
	if (path.length >= 3) {
		unichar first = [path characterAtIndex:0];
		BOOL drive = ((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z'))
				  && [path characterAtIndex:1] == ':';
		if (drive && ([path characterAtIndex:2] == '\\' || [path characterAtIndex:2] == '/')) {
			return YES;
		}
	}
	return [path hasPrefix:@"\\\\"];
#else
	return [path hasPrefix:@"/"];
#endif
}

static BOOL MADValidateDatabaseName(NSString *database, NSError **error) {
	if (database.length == 0) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidDatabase, @"database", database ?: @"");
		}
		return NO;
	}
	for (NSUInteger i = 0; i < database.length; i++) {
		unichar character = [database characterAtIndex:i];
		if (character < 0x20 || character == 0x7f || character == 0x0000) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidDatabase, @"database", database);
			}
			return NO;
		}
	}
	return YES;
}

/// Returns NO when the value is malformed; *outInstance is nil for an absent
/// instance and the lowercase spelling otherwise.
static BOOL MADNormalizedInstance(NSString *rawInstance, NSString **outInstance, NSError **error) {
	NSString *instance = [MADTrimmedString(rawInstance) lowercaseString];
	*outInstance = nil;
	if (instance.length == 0) {
		return YES;
	}
	if (instance.length > 128) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidInstance, @"instance", instance);
		}
		return NO;
	}
	for (NSUInteger i = 0; i < instance.length; i++) {
		unichar character = [instance characterAtIndex:i];
		BOOL okay = (character >= 'a' && character <= 'z')
				 || (character >= '0' && character <= '9')
				 || character == '_' || character == '-' || character == '.';
		if (!okay) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidInstance, @"instance", instance);
			}
			return NO;
		}
	}
	*outInstance = instance;
	return YES;
}

static void MADAppendLengthPrefixed(NSMutableData *buffer, NSString *value) {
	NSData *bytes = [value dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	uint32_t length = (uint32_t)bytes.length;
	uint8_t header[4] = {
		(uint8_t)(length >> 24), (uint8_t)(length >> 16),
		(uint8_t)(length >> 8), (uint8_t)length,
	};
	[buffer appendBytes:header length:sizeof(header)];
	[buffer appendData:bytes];
}

#pragma mark - Endpoint

@interface MADEndpointDescriptor ()
- (instancetype)initWithDriver:(NSString *)driver
						  host:(NSString *)host
						  port:(NSInteger)port
					  database:(NSString *)database
					  instance:(NSString *)instance
					sqlitePath:(NSString *)sqlitePath
						  auth:(NSString *)auth
				 transportMode:(NSString *)transportMode
					serverName:(NSString *)serverName
				   trustPolicy:(NSString *)trustPolicy;
@end

@implementation MADEndpointDescriptor

+ (MADEndpointDescriptor *)descriptorWithDriver:(NSString *)driver
										   host:(NSString *)host
										   port:(NSInteger)port
									   database:(NSString *)database
									   instance:(NSString *)instance
									 sqlitePath:(NSString *)sqlitePath
										   auth:(NSString *)auth
								  transportMode:(NSString *)transportMode
									 serverName:(NSString *)serverName
									trustPolicy:(NSString *)trustPolicy
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self descriptorWithDriver: driver
								 host: host
								 port: port
							 database: database
							 instance: instance
						   sqlitePath: sqlitePath
								 auth: auth
						transportMode: transportMode
						   serverName: serverName
						  trustPolicy: trustPolicy
					 trustAnchorSha256: nil
								error: error];
}

+ (MADEndpointDescriptor *)descriptorWithDriver:(NSString *)driver
										   host:(NSString *)host
										   port:(NSInteger)port
									   database:(NSString *)database
									   instance:(NSString *)instance
									 sqlitePath:(NSString *)sqlitePath
										   auth:(NSString *)auth
								  transportMode:(NSString *)transportMode
									 serverName:(NSString *)serverName
									trustPolicy:(NSString *)trustPolicy
							  trustAnchorSha256:(NSString *)trustAnchorSha256
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (driver == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADEndpointDescriptor descriptorWithDriver:...] received a nil driver."];
	}
	NSString *token = MADNormalizedDriverToken(driver);
	if (token == nil) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidDriver, @"driver", driver);
		}
		return nil;
	}

	NSString *normalizedHost = MADNormalizedHost(host ?: @"", @"host", error);
	if (normalizedHost == nil) {
		return nil;
	}

	NSString *normalizedAnchor = nil;
	if (trustAnchorSha256 != nil) {
		NSString *trimmed = [MADTrimmedString(trustAnchorSha256) lowercaseString];
		BOOL hex = trimmed.length == 64;
		if (hex) {
			NSCharacterSet *notHex = [[NSCharacterSet characterSetWithCharactersInString: @"0123456789abcdef"] invertedSet];
			hex = [trimmed rangeOfCharacterFromSet: notHex].location == NSNotFound;
		}
		if (!hex) {
			if (error) *error = MADEndpointFieldError(MADEndpointErrorInvalidTrustAnchor, @"trustAnchorSha256", trustAnchorSha256);
			return nil;
		}
		normalizedAnchor = trimmed;
	}
	NSString *normalizedAuth = auth == nil ? nil : [MADTrimmedString(auth) lowercaseString];
	NSString *normalizedMode = transportMode == nil ? nil : [MADTrimmedString(transportMode) lowercaseString];
	NSString *normalizedPolicy = trustPolicy == nil ? nil : [MADTrimmedString(trustPolicy) lowercaseString];
	NSString *normalizedServerName = nil;
	if (serverName != nil) {
		normalizedServerName = MADNormalizedHost(serverName, @"serverName", error);
		if (normalizedServerName == nil) {
			return nil;
		}
	}
	NSString *normalizedInstance = nil;
	if (!MADNormalizedInstance(instance, &normalizedInstance, error)) {
		return nil;
	}

	if ([token isEqualToString:MADEndpointDriverSQLite3]) {
		NSString *path = MADTrimmedString(sqlitePath ?: @"");
		if (path.length == 0 || !MADIsAbsolutePath(path)) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidSQLitePath, @"sqlitePath", path);
			}
			return nil;
		}
		if (normalizedHost.length > 0) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, @"host", normalizedHost);
			}
			return nil;
		}
		if (normalizedInstance != nil) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidInstance, @"instance", normalizedInstance);
			}
			return nil;
		}
		if (port != 0) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidPort, @"port",
											   [NSString stringWithFormat:@"%ld", (long)port]);
			}
			return nil;
		}
		NSString *normalizedDatabase = database;
		if (normalizedDatabase.length == 0) {
			normalizedDatabase = path.lastPathComponent;
		}
		if (!MADValidateDatabaseName(normalizedDatabase, error)) {
			return nil;
		}
		NSString *authKind = normalizedAuth ?: MADEndpointAuthNone;
		if (![authKind isEqualToString:MADEndpointAuthNone]) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidAuth, @"auth", authKind);
			}
			return nil;
		}
		NSString *mode = normalizedMode ?: MADEndpointTransportModePlaintext;
		if (![mode isEqualToString:MADEndpointTransportModePlaintext]) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidTransportMode, @"transportMode", mode);
			}
			return nil;
		}
		NSString *policy = normalizedPolicy ?: MADEndpointTrustPolicySystem;
		if (![policy isEqualToString:MADEndpointTrustPolicySystem]) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidTrustPolicy, @"trustPolicy", policy);
			}
			return nil;
		}
		if (normalizedServerName.length > 0) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidServerName, @"serverName", normalizedServerName);
			}
			return nil;
		}
		if (normalizedAnchor != nil) {
			if (error) {
				*error = MADEndpointFieldError(MADEndpointErrorInvalidTrustAnchor, @"trustAnchorSha256", normalizedAnchor);
			}
			return nil;
		}
		return [[MADEndpointDescriptor alloc] initWithDriver:token
														host:@""
														port:0
													database:normalizedDatabase
													instance:nil
												  sqlitePath:path
														auth:authKind
											   transportMode:mode
												  serverName:@""
												 trustPolicy:policy
										   trustAnchorSha256:nil];
	}

	// Server-backed drivers: mysql, postgres, sqlserver.
	if (normalizedHost.length == 0) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidHost, @"host", @"");
		}
		return nil;
	}
	if (port < 0 || port > 65535) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidPort, @"port",
										   [NSString stringWithFormat:@"%ld", (long)port]);
		}
		return nil;
	}
	NSInteger effectivePort = port == 0 ? MADDefaultPortForDriver(token) : port;
	if (effectivePort <= 0) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidPort, @"port",
										   [NSString stringWithFormat:@"%ld", (long)port]);
		}
		return nil;
	}
	if (!MADValidateDatabaseName(database, error)) {
		return nil;
	}
	if (sqlitePath != nil && MADTrimmedString(sqlitePath).length > 0) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidSQLitePath, @"sqlitePath", sqlitePath);
		}
		return nil;
	}
	if (normalizedInstance != nil && ![token isEqualToString:MADEndpointDriverSQLServer]) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidInstance, @"instance", normalizedInstance);
		}
		return nil;
	}
	NSString *authKind = normalizedAuth ?: MADEndpointAuthPassword;
	if (![authKind isEqualToString:MADEndpointAuthPassword]
		&& ![authKind isEqualToString:MADEndpointAuthNone]) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidAuth, @"auth", authKind);
		}
		return nil;
	}
	NSString *mode = normalizedMode ?: MADEndpointTransportModeVerifyFull;
	BOOL modeKnown = [mode isEqualToString:MADEndpointTransportModeVerifyFull]
				  || [mode isEqualToString:MADEndpointTransportModeVerifyCA]
				  || [mode isEqualToString:MADEndpointTransportModeRequire]
				  || [mode isEqualToString:MADEndpointTransportModePrefer]
				  || [mode isEqualToString:MADEndpointTransportModeAllow]
				  || [mode isEqualToString:MADEndpointTransportModeDisable]
				  || [mode isEqualToString:MADEndpointTransportModePlaintext];
	if (!modeKnown) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidTransportMode, @"transportMode", mode);
		}
		return nil;
	}
	BOOL verifying = [mode isEqualToString:MADEndpointTransportModeVerifyFull]
				  || [mode isEqualToString:MADEndpointTransportModeVerifyCA];
	NSString *policy = normalizedPolicy ?: MADEndpointTrustPolicySystem;
	BOOL policyKnown = [policy isEqualToString:MADEndpointTrustPolicySystem]
					|| [policy isEqualToString:MADEndpointTrustPolicyInsecure]
					|| [policy isEqualToString:MADEndpointTrustPolicyPinned];
	if (!policyKnown) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidTrustPolicy, @"trustPolicy", policy);
		}
		return nil;
	}
	if (verifying && [policy isEqualToString:MADEndpointTrustPolicyInsecure]) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidTrustPolicy, @"trustPolicy", policy);
		}
		return nil;
	}
	NSString *effectiveServerName = normalizedServerName.length > 0 ? normalizedServerName : @"";
	if (effectiveServerName.length == 0 && verifying) {
		effectiveServerName = normalizedHost;
	}
	if (verifying && effectiveServerName.length == 0) {
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidServerName, @"serverName", @"");
		}
		return nil;
	}
	if (normalizedAnchor != nil && ![policy isEqualToString:MADEndpointTrustPolicySystem]) {
		// A trust anchor is the system policy's CA bundle; naming one while asking
		// for another policy would describe two different trust decisions.
		if (error) {
			*error = MADEndpointFieldError(MADEndpointErrorInvalidTrustPolicy, @"trustPolicy", policy);
		}
		return nil;
	}

	return [[MADEndpointDescriptor alloc] initWithDriver:token
													host:normalizedHost
													port:effectivePort
												database:database
												instance:normalizedInstance
											  sqlitePath:nil
													auth:authKind
										   transportMode:mode
											  serverName:effectiveServerName
											 trustPolicy:policy
									   trustAnchorSha256:normalizedAnchor];
}

- (instancetype)initWithDriver:(NSString *)driver
						  host:(NSString *)host
						  port:(NSInteger)port
					  database:(NSString *)database
					  instance:(NSString *)instance
					sqlitePath:(NSString *)sqlitePath
						  auth:(NSString *)auth
				 transportMode:(NSString *)transportMode
					serverName:(NSString *)serverName
				   trustPolicy:(NSString *)trustPolicy
			 trustAnchorSha256:(NSString *)trustAnchorSha256 {
	if (self = [super init]) {
		_driver = [driver copy];
		_host = [host copy];
		_port = port;
		_database = [database copy];
		_instance = [instance copy];
		_sqlitePath = [sqlitePath copy];
		_auth = [auth copy];
		_transportMode = [transportMode copy];
		_serverName = [serverName copy];
		_trustPolicy = [trustPolicy copy];
		_trustAnchorSha256 = [trustAnchorSha256 copy];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (NSInteger)fingerprintVersion {
	return self.trustAnchorSha256.length > 0 ? 2 : 1;
}

- (NSString *)endpointSHA256 {
	NSMutableData *buffer = [NSMutableData dataWithCapacity:256];
	NSString *label = self.fingerprintVersion == 2 ? @"MAD-ENDPOINT-V2" : @"MAD-ENDPOINT-V1";
	NSData *prefix = [label dataUsingEncoding:NSASCIIStringEncoding] ?: [NSData data];
	[buffer appendData:prefix];
	uint8_t zero = 0;
	[buffer appendBytes:&zero length:1];
	MADAppendLengthPrefixed(buffer, self.driver);
	MADAppendLengthPrefixed(buffer, self.host);
	MADAppendLengthPrefixed(buffer, [NSString stringWithFormat:@"%ld", (long)self.port]);
	MADAppendLengthPrefixed(buffer, self.database);
	if (self.instance == nil) {
		uint8_t absent[4] = { 0xff, 0xff, 0xff, 0xff };
		[buffer appendBytes:absent length:sizeof(absent)];
	} else {
		MADAppendLengthPrefixed(buffer, self.instance);
	}
	MADAppendLengthPrefixed(buffer, self.auth);
	MADAppendLengthPrefixed(buffer, self.transportMode);
	MADAppendLengthPrefixed(buffer, self.serverName);
	MADAppendLengthPrefixed(buffer, self.trustPolicy);
	if (self.fingerprintVersion == 2) {
		MADAppendLengthPrefixed(buffer, self.trustAnchorSha256);
	}
	return [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:buffer]];
}

- (NSDictionary<NSString *, id> *)portableDictionary {
	NSMutableDictionary *dictionary = [@{
		@"driver" : self.driver,
		@"host" : self.host,
		@"port" : @(self.port),
		@"database" : self.database,
		@"instance" : self.instance ?: (id)[NSNull null],
		@"sqlitePath" : self.sqlitePath ?: (id)[NSNull null],
		@"auth" : self.auth,
		@"transportMode" : self.transportMode,
		@"serverName" : self.serverName,
		@"trustPolicy" : self.trustPolicy,
	} mutableCopy];
	// Omitted for the system trust store, so a v1-shaped record is unchanged
	// and an older strict decoder can still read it.
	if (self.trustAnchorSha256.length > 0) {
		dictionary[@"trustAnchorSha256"] = self.trustAnchorSha256;
	}
	return dictionary;
}

+ (MADEndpointDescriptor *)descriptorWithPortableDictionary:(NSDictionary<NSString *, id> *)dictionary
													  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (dictionary == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADEndpointDescriptor descriptorWithPortableDictionary:error:] received nil."];
	}
	NSSet<NSString *> *knownKeys = [NSSet setWithArray:@[
		@"driver", @"host", @"port", @"database", @"instance", @"sqlitePath",
		@"auth", @"transportMode", @"serverName", @"trustPolicy", @"trustAnchorSha256",
	]];
	for (NSString *key in dictionary) {
		if (![key isKindOfClass:[NSString class]] || ![knownKeys containsObject:key]) {
			if (error) {
				*error = MADEndpointError(MADEndpointErrorInvalidDictionary, key,
										 [dictionary[key] description],
										 [NSString stringWithFormat:@"The endpoint field \"%@\" is not known.", key]);
			}
			return nil;
		}
	}
	for (NSString *key in knownKeys) {
		if ([key isEqualToString: @"trustAnchorSha256"]) continue;	// optional
		if (dictionary[key] == nil) {
			if (error) {
				*error = MADEndpointError(MADEndpointErrorInvalidDictionary, key, @"",
										 [NSString stringWithFormat:@"The endpoint field \"%@\" is missing.", key]);
			}
			return nil;
		}
	}

	NSArray<NSString *> *stringKeys = @[ @"driver", @"host", @"database", @"auth",
										 @"transportMode", @"serverName", @"trustPolicy" ];
	for (NSString *key in stringKeys) {
		if (![dictionary[key] isKindOfClass:[NSString class]]) {
			if (error) {
				*error = MADEndpointError(MADEndpointErrorInvalidDictionary, key,
										 [dictionary[key] description],
										 [NSString stringWithFormat:@"The endpoint field \"%@\" must be a string.", key]);
			}
			return nil;
		}
	}
	NSNumber *port = dictionary[@"port"];
	if (![port isKindOfClass:[NSNumber class]]) {
		if (error) {
			*error = MADEndpointError(MADEndpointErrorInvalidDictionary, @"port",
									 [port description],
									 @"The endpoint field \"port\" must be an integer.");
		}
		return nil;
	}
	id instanceValue = dictionary[@"instance"];
	if (instanceValue != [NSNull null] && ![instanceValue isKindOfClass:[NSString class]]) {
		if (error) {
			*error = MADEndpointError(MADEndpointErrorInvalidDictionary, @"instance",
									 [instanceValue description],
									 @"The endpoint field \"instance\" must be a string or null.");
		}
		return nil;
	}
	id sqlitePathValue = dictionary[@"sqlitePath"];
	if (sqlitePathValue != [NSNull null] && ![sqlitePathValue isKindOfClass:[NSString class]]) {
		if (error) {
			*error = MADEndpointError(MADEndpointErrorInvalidDictionary, @"sqlitePath",
									 [sqlitePathValue description],
									 @"The endpoint field \"sqlitePath\" must be a string or null.");
		}
		return nil;
	}

	NSString *driverValue = dictionary[@"driver"];
	NSString *hostValue = dictionary[@"host"];
	NSString *databaseValue = dictionary[@"database"];
	NSString *authValue = dictionary[@"auth"];
	NSString *transportModeValue = dictionary[@"transportMode"];
	NSString *serverNameValue = dictionary[@"serverName"];
	NSString *trustPolicyValue = dictionary[@"trustPolicy"];
	id trustAnchorValue = dictionary[@"trustAnchorSha256"];
	if (trustAnchorValue != nil && trustAnchorValue != [NSNull null] &&
		![trustAnchorValue isKindOfClass:[NSString class]]) {
		if (error) {
			*error = MADEndpointError(MADEndpointErrorInvalidDictionary, @"trustAnchorSha256",
									 [trustAnchorValue description],
									 @"The endpoint field \"trustAnchorSha256\" must be a string or null.");
		}
		return nil;
	}
	return [self descriptorWithDriver:driverValue
								 host:hostValue
								 port:port.integerValue
							 database:databaseValue
							 instance:instanceValue == [NSNull null] ? nil : instanceValue
						   sqlitePath:sqlitePathValue == [NSNull null] ? nil : sqlitePathValue
								 auth:authValue
						transportMode:transportModeValue
						   serverName:serverNameValue
						  trustPolicy:trustPolicyValue
					trustAnchorSha256:trustAnchorValue == [NSNull null] ? nil : trustAnchorValue
								error:error];
}

- (BOOL)isEqualToEndpoint:(MADEndpointDescriptor *)other {
	if (other == nil) {
		return NO;
	}
	return [self.driver isEqualToString:other.driver]
		&& [self.host isEqualToString:other.host]
		&& self.port == other.port
		&& [self.database isEqualToString:other.database]
		&& MADEqualStrings(self.instance, other.instance)
		&& MADEqualStrings(self.sqlitePath, other.sqlitePath)
		&& [self.auth isEqualToString:other.auth]
		&& [self.transportMode isEqualToString:other.transportMode]
		&& [self.serverName isEqualToString:other.serverName]
		&& [self.trustPolicy isEqualToString:other.trustPolicy]
		&& MADEqualStrings(self.trustAnchorSha256, other.trustAnchorSha256);
}

- (BOOL)isEqual:(id)object {
	if (self == object) {
		return YES;
	}
	if (![object isKindOfClass:[MADEndpointDescriptor class]]) {
		return NO;
	}
	return [self isEqualToEndpoint:object];
}

- (NSUInteger)hash {
	NSUInteger hash = self.driver.hash;
	hash ^= self.host.hash * 31u;
	hash ^= (NSUInteger)self.port * 17u;
	hash ^= self.database.hash * 13u;
	hash ^= self.instance.hash * 7u;
	hash ^= self.sqlitePath.hash * 5u;
	hash ^= self.auth.hash * 3u;
	hash ^= self.transportMode.hash;
	hash ^= self.serverName.hash * 11u;
	hash ^= self.trustPolicy.hash * 19u;
	hash ^= self.trustAnchorSha256.hash * 23u;
	return hash;
}

- (NSString *)description {
	if ([self.driver isEqualToString:MADEndpointDriverSQLite3]) {
		return [NSString stringWithFormat:@"<%@ sqlite3 %@>", self.class, self.database];
	}
	return [NSString stringWithFormat:@"<%@ %@ %@:%ld/%@>", self.class, self.driver,
			self.host, (long)self.port, self.database];
}

@end
