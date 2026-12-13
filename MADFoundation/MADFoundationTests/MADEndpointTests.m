//
//  MADEndpointTests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The MAD-ENDPOINT-V1 conformance vector and the normalization contract:
//  aliases, host trimming and lowercasing, IP literals, port defaults,
//  database case, the SQL Server instance, and strict portable dictionaries.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADEndpointDescriptor.h>

static NSString * const MADEndpointConformanceDigest =
	@"f1d2f806028b861a14ce735f43abd91c49039ff646ac98f1a9451bd9a4eeb076";

// The same endpoint with the anchor 64 x "a": "MAD-ENDPOINT-V2", a zero byte,
// the ordered length-prefixed fields, then the anchor digest as the last field.
static NSString * const MADEndpointV2ConformanceDigest =
	@"32497db35060d75a085a221b849cb09ffd6aa09073b558eb1e611857e56d302e";

@interface MADEndpointTests : XCTestCase
@end

@implementation MADEndpointTests

- (MADEndpointDescriptor *)descriptorWithDriver:(NSString *)driver
										   host:(NSString *)host
										   port:(NSInteger)port
									   database:(NSString *)database
									   instance:(NSString *)instance
									 sqlitePath:(NSString *)sqlitePath
										   auth:(NSString *)auth
								  transportMode:(NSString *)transportMode
									 serverName:(NSString *)serverName
									trustPolicy:(NSString *)trustPolicy {
	NSError *error = nil;
	MADEndpointDescriptor *endpoint =
		[MADEndpointDescriptor descriptorWithDriver:driver host:host port:port database:database
										   instance:instance sqlitePath:sqlitePath auth:auth
									  transportMode:transportMode serverName:serverName
										trustPolicy:trustPolicy error:&error];
	XCTAssertNotNil(endpoint, @"endpoint error: %@", error);
	XCTAssertNil(error);
	return endpoint;
}

- (MADEndpointDescriptor *)mysqlEndpoint {
	return [self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:3306
							 database:@"billing" instance:nil sqlitePath:nil auth:@"password"
						transportMode:@"verify-full" serverName:@"billing.example.com"
						  trustPolicy:@"system"];
}

#pragma mark - Conformance vector

- (void)testConformanceVector {
	MADEndpointDescriptor *endpoint = [self mysqlEndpoint];
	XCTAssertEqualObjects(endpoint.driver, MADEndpointDriverMySQL);
	XCTAssertEqualObjects(endpoint.host, @"billing.example.com");
	XCTAssertEqual(endpoint.port, 3306);
	XCTAssertEqualObjects(endpoint.database, @"billing");
	XCTAssertNil(endpoint.instance);
	XCTAssertEqualObjects(endpoint.auth, MADEndpointAuthPassword);
	XCTAssertEqualObjects(endpoint.transportMode, MADEndpointTransportModeVerifyFull);
	XCTAssertEqualObjects(endpoint.serverName, @"billing.example.com");
	XCTAssertEqualObjects(endpoint.trustPolicy, MADEndpointTrustPolicySystem);
	XCTAssertEqualObjects(endpoint.endpointSHA256, MADEndpointConformanceDigest);
}

- (void)testDefaultsProduceTheConformanceDigest {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:0
						  database:@"billing" instance:nil sqlitePath:nil auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqual(endpoint.port, 3306);
	XCTAssertEqualObjects(endpoint.auth, MADEndpointAuthPassword);
	XCTAssertEqualObjects(endpoint.transportMode, MADEndpointTransportModeVerifyFull);
	XCTAssertEqualObjects(endpoint.serverName, @"billing.example.com");
	XCTAssertEqualObjects(endpoint.trustPolicy, MADEndpointTrustPolicySystem);
	XCTAssertEqualObjects(endpoint.endpointSHA256, MADEndpointConformanceDigest);
}

- (void)testDigestChangesWithEachComponent {
	MADEndpointDescriptor *base = [self mysqlEndpoint];
	NSMutableSet<NSString *> *digests = [NSMutableSet setWithObject:base.endpointSHA256];
	NSArray<MADEndpointDescriptor *> *variants = @[
		[self descriptorWithDriver:@"mysql" host:@"billing2.example.com" port:3306
						  database:@"billing" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"billing2.example.com"
					   trustPolicy:@"system"],
		[self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:3307
						  database:@"billing" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"billing.example.com"
					   trustPolicy:@"system"],
		[self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:3306
						  database:@"Billing" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"billing.example.com"
					   trustPolicy:@"system"],
		[self descriptorWithDriver:@"sqlserver" host:@"billing.example.com" port:3306
						  database:@"billing" instance:@"prod" sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"billing.example.com"
					   trustPolicy:@"system"],
	];
	for (MADEndpointDescriptor *variant in variants) {
		[digests addObject:variant.endpointSHA256];
	}
	XCTAssertEqual(digests.count, variants.count + 1);
}

#pragma mark - Driver aliases and ports

- (void)testDriverAliases {
	NSDictionary<NSString *, NSString *> *aliases = @{
		@"MySQL" : MADEndpointDriverMySQL,
		@"PostgreSQL" : MADEndpointDriverPostgres,
		@"postgres" : MADEndpointDriverPostgres,
		@"TDS" : MADEndpointDriverSQLServer,
		@"sql server" : MADEndpointDriverSQLServer,
	};
	for (NSString *alias in aliases) {
		MADEndpointDescriptor *endpoint =
			[self descriptorWithDriver:alias host:@"db.example.com" port:0 database:@"db"
							  instance:nil sqlitePath:nil auth:nil transportMode:nil
							serverName:nil trustPolicy:nil];
		XCTAssertEqualObjects(endpoint.driver, aliases[alias], @"alias %@", alias);
	}
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"oracle" host:@"db.example.com"
														port:0 database:@"db" instance:nil
													sqlitePath:nil auth:nil transportMode:nil
													serverName:nil trustPolicy:nil error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidDriver);
}

- (void)testDefaultPorts {
	XCTAssertEqual([self descriptorWithDriver:@"mysql" host:@"db.example.com" port:0
									 database:@"db" instance:nil sqlitePath:nil auth:nil
								transportMode:nil serverName:nil trustPolicy:nil].port, 3306);
	XCTAssertEqual([self descriptorWithDriver:@"postgres" host:@"db.example.com" port:0
									 database:@"db" instance:nil sqlitePath:nil auth:nil
								transportMode:nil serverName:nil trustPolicy:nil].port, 5432);
	XCTAssertEqual([self descriptorWithDriver:@"sqlserver" host:@"db.example.com" port:0
									 database:@"db" instance:nil sqlitePath:nil auth:nil
								transportMode:nil serverName:nil trustPolicy:nil].port, 1433);
}

- (void)testExplicitPortWins {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"mysql" host:@"db.example.com" port:13306
						  database:@"db" instance:nil sqlitePath:nil auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqual(endpoint.port, 13306);
}

- (void)testInvalidPorts {
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"mysql" host:@"db.example.com"
														port:-1 database:@"db" instance:nil
													sqlitePath:nil auth:nil transportMode:nil
													serverName:nil trustPolicy:nil error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidPort);
	error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"mysql" host:@"db.example.com"
														port:70000 database:@"db" instance:nil
													sqlitePath:nil auth:nil transportMode:nil
													serverName:nil trustPolicy:nil error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidPort);
}

#pragma mark - Hosts

- (void)testHostIsTrimmedAndLowercased {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"mysql" host:@"  Billing.Example.COM  " port:3306
						  database:@"billing" instance:nil sqlitePath:nil auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqualObjects(endpoint.host, @"billing.example.com");
	XCTAssertEqualObjects(endpoint.serverName, @"billing.example.com");
}

- (void)testIPv4LeadingZerosAreNormalized {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"postgres" host:@"010.001.002.003" port:5432
						  database:@"db" instance:nil sqlitePath:nil auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqualObjects(endpoint.host, @"10.1.2.3");
	XCTAssertEqualObjects(endpoint.serverName, @"10.1.2.3");
}

- (void)testIPv6IsLowercasedButNotRespelled {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"postgres" host:@"FE80::0001" port:5432
						  database:@"db" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"FE80::0001" trustPolicy:@"system"];
	XCTAssertEqualObjects(endpoint.host, @"fe80::0001");
	XCTAssertEqualObjects(endpoint.serverName, @"fe80::0001");
}

- (void)testBracketedIPv6 {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"postgres" host:@"[FE80::1]" port:5432
						  database:@"db" instance:nil sqlitePath:nil auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqualObjects(endpoint.host, @"[fe80::1]");
	XCTAssertEqualObjects(endpoint.serverName, @"[fe80::1]");
}

- (void)testHostListsAndConnectionFragmentsAreRejected {
	NSArray<NSString *> *badHosts = @[
		@"db1.example.com,db2.example.com",
		@"db1;db2",
		@"Server=db1;Database=billing",
		@"db.example.com:3306",
		@"tcp:db.example.com",
		@"http://db.example.com",
		@"db example",
		@"",
	];
	for (NSString *host in badHosts) {
		NSError *error = nil;
		XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"mysql" host:host port:3306
														  database:@"db" instance:nil
													   sqlitePath:nil auth:nil transportMode:nil
													   serverName:nil trustPolicy:nil error:&error],
					 @"host %@", host);
		XCTAssertEqual(error.code, MADEndpointErrorInvalidHost, @"host %@", host);
	}
}

#pragma mark - Database and instance

- (void)testDatabaseCaseIsPreserved {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"mysql" host:@"db.example.com" port:3306
						  database:@"BillingProd" instance:nil sqlitePath:nil auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqualObjects(endpoint.database, @"BillingProd");
}

- (void)testSQLServerInstanceIsLowercased {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"sqlserver" host:@"db.example.com" port:0
						  database:@"db" instance:@"SQLEXPRESS" sqlitePath:nil auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqualObjects(endpoint.instance, @"sqlexpress");
	NSDictionary *dictionary = [endpoint portableDictionary];
	XCTAssertEqualObjects(dictionary[@"instance"], @"sqlexpress");
}

- (void)testInstanceIsRejectedForOtherDrivers {
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"mysql" host:@"db.example.com"
														port:3306 database:@"db" instance:@"prod"
													sqlitePath:nil auth:nil transportMode:nil
													serverName:nil trustPolicy:nil error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidInstance);
}

- (void)testInstanceIsAlwaysPresentInThePortableDictionary {
	MADEndpointDescriptor *endpoint = [self mysqlEndpoint];
	NSDictionary *dictionary = [endpoint portableDictionary];
	XCTAssertNotNil(dictionary[@"instance"]);
	XCTAssertEqualObjects(dictionary[@"instance"], [NSNull null]);
}

#pragma mark - Transport and trust

- (void)testVerifyingModeRequiresATrustedPolicy {
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"postgres" host:@"db.example.com"
														port:5432 database:@"db" instance:nil
													sqlitePath:nil auth:@"password"
											   transportMode:@"verify-full"
												  serverName:@"db.example.com"
												 trustPolicy:@"insecure" error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidTrustPolicy);
}

- (void)testServerNameDefaultsToHostOnlyWhenVerifying {
	MADEndpointDescriptor *plaintext =
		[self descriptorWithDriver:@"postgres" host:@"db.example.com" port:5432
						  database:@"db" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"disable" serverName:nil trustPolicy:@"system"];
	XCTAssertEqualObjects(plaintext.serverName, @"");
	MADEndpointDescriptor *verifying =
		[self descriptorWithDriver:@"postgres" host:@"db.example.com" port:5432
						  database:@"db" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:nil trustPolicy:@"system"];
	XCTAssertEqualObjects(verifying.serverName, @"db.example.com");
}

- (void)testUnknownTransportModeIsRejected {
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"postgres" host:@"db.example.com"
														port:5432 database:@"db" instance:nil
													sqlitePath:nil auth:@"password"
											   transportMode:@"ssl-always" serverName:@"db.example.com"
												 trustPolicy:@"system" error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidTransportMode);
}

#pragma mark - SQLite

- (void)testSQLiteNormalization {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"Sqlite 3" host:nil port:0 database:nil
						  instance:nil sqlitePath:@"/tmp/Chinook.sqlite3" auth:nil
					 transportMode:nil serverName:nil trustPolicy:nil];
	XCTAssertEqualObjects(endpoint.driver, MADEndpointDriverSQLite3);
	XCTAssertEqualObjects(endpoint.host, @"");
	XCTAssertEqual(endpoint.port, 0);
	XCTAssertEqualObjects(endpoint.database, @"Chinook.sqlite3");
	XCTAssertEqualObjects(endpoint.sqlitePath, @"/tmp/Chinook.sqlite3");
	XCTAssertEqualObjects(endpoint.auth, MADEndpointAuthNone);
	XCTAssertEqualObjects(endpoint.transportMode, MADEndpointTransportModePlaintext);
	XCTAssertEqualObjects(endpoint.trustPolicy, MADEndpointTrustPolicySystem);
	XCTAssertEqualObjects(endpoint.serverName, @"");
}

- (void)testSQLiteRejectsRelativePathAndServerFields {
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"sqlite3" host:nil port:0
													 database:nil instance:nil sqlitePath:@"relative.db"
														auth:nil transportMode:nil serverName:nil
												 trustPolicy:nil error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidSQLitePath);

	error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"sqlite3" host:@"db.example.com"
														port:0 database:@"db" instance:nil
													sqlitePath:@"/tmp/db.sqlite3" auth:nil
												transportMode:nil serverName:nil trustPolicy:nil
													   error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidHost);

	error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"sqlite3" host:nil port:3306
													 database:@"db" instance:nil
												 sqlitePath:@"/tmp/db.sqlite3" auth:nil
											   transportMode:nil serverName:nil trustPolicy:nil
													  error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidPort);
}

#pragma mark - Portable dictionary

- (void)testPortableDictionaryRoundTrip {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"sqlserver" host:@"DB.Example.com" port:1433
						  database:@"AdventureWorks" instance:@"PROD" sqlitePath:nil
							 auth:@"password" transportMode:@"verify-ca"
						serverName:@"DB.Example.com" trustPolicy:@"pinned"];
	NSDictionary *dictionary = [endpoint portableDictionary];
	NSError *error = nil;
	MADEndpointDescriptor *decoded =
		[MADEndpointDescriptor descriptorWithPortableDictionary:dictionary error:&error];
	XCTAssertNotNil(decoded, @"decode error: %@", error);
	XCTAssertNil(error);
	XCTAssertTrue([endpoint isEqualToEndpoint:decoded]);
	XCTAssertEqualObjects(endpoint.endpointSHA256, decoded.endpointSHA256);
	XCTAssertEqual(endpoint.hash, decoded.hash);
}

- (void)testPortableDictionaryRejectsUnknownAndMissingFields {
	NSMutableDictionary *dictionary = [[self mysqlEndpoint] portableDictionary].mutableCopy;
	dictionary[@"extra"] = @YES;
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithPortableDictionary:dictionary error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidDictionary);

	dictionary = [[self mysqlEndpoint] portableDictionary].mutableCopy;
	[dictionary removeObjectForKey:@"driver"];
	error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithPortableDictionary:dictionary error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidDictionary);

	dictionary = [[self mysqlEndpoint] portableDictionary].mutableCopy;
	dictionary[@"port"] = @"3306";
	error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithPortableDictionary:dictionary error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidDictionary);
}

- (void)testSQLitePortableDictionaryRoundTrip {
	MADEndpointDescriptor *endpoint =
		[self descriptorWithDriver:@"sqlite3" host:nil port:0 database:nil instance:nil
						sqlitePath:@"/Users/test/report.sqlite3" auth:nil transportMode:nil
						serverName:nil trustPolicy:nil];
	NSError *error = nil;
	MADEndpointDescriptor *decoded =
		[MADEndpointDescriptor descriptorWithPortableDictionary:[endpoint portableDictionary]
														 error:&error];
	XCTAssertNotNil(decoded);
	XCTAssertTrue([endpoint isEqualToEndpoint:decoded]);
}

- (MADEndpointDescriptor *)mysqlEndpointWithTrustAnchor:(NSString *)trustAnchor
												  error:(NSError **)error {
	return [MADEndpointDescriptor descriptorWithDriver:@"mysql"
												  host:@"billing.example.com"
												  port:3306
											  database:@"billing"
											  instance:nil
											sqlitePath:nil
												  auth:@"password"
										 transportMode:@"verify-full"
											serverName:@"billing.example.com"
										   trustPolicy:@"system"
									 trustAnchorSha256:trustAnchor
												 error:error];
}

- (void)testSystemTrustKeepsTheV1ConformanceDigest {
	MADEndpointDescriptor *endpoint = [self mysqlEndpoint];
	XCTAssertEqual(endpoint.fingerprintVersion, 1);
	XCTAssertNil(endpoint.trustAnchorSha256);
	XCTAssertEqualObjects(endpoint.endpointSHA256, MADEndpointConformanceDigest);
	XCTAssertNil(endpoint.portableDictionary[@"trustAnchorSha256"]);
}

- (void)testTrustAnchorVersionsAndRoundTripsTheIdentity {
	NSString *anchor = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
	NSError *error = nil;
	MADEndpointDescriptor *endpoint = [self mysqlEndpointWithTrustAnchor:anchor error:&error];
	XCTAssertNotNil(endpoint, @"endpoint error: %@", error);
	XCTAssertEqual(endpoint.fingerprintVersion, 2);
	XCTAssertEqualObjects(endpoint.trustAnchorSha256, anchor);
	XCTAssertEqualObjects(endpoint.endpointSHA256, MADEndpointV2ConformanceDigest);
	XCTAssertNotEqualObjects(endpoint.endpointSHA256, MADEndpointConformanceDigest);

	NSDictionary *portable = [endpoint portableDictionary];
	XCTAssertEqualObjects(portable[@"trustAnchorSha256"], anchor);
	MADEndpointDescriptor *decoded =
		[MADEndpointDescriptor descriptorWithPortableDictionary:portable error:&error];
	XCTAssertNotNil(decoded, @"decode error: %@", error);
	XCTAssertTrue([endpoint isEqualToEndpoint:decoded]);
	XCTAssertEqualObjects(endpoint.endpointSHA256, decoded.endpointSHA256);

	NSString *other = @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
	MADEndpointDescriptor *different = [self mysqlEndpointWithTrustAnchor:other error:&error];
	XCTAssertNotNil(different);
	XCTAssertFalse([endpoint isEqualToEndpoint:different]);
	XCTAssertNotEqualObjects(endpoint.endpointSHA256, different.endpointSHA256);
}

- (void)testTrustAnchorRequiresTheSystemPolicy {
	NSError *error = nil;
	XCTAssertNil([MADEndpointDescriptor descriptorWithDriver:@"mysql"
														host:@"billing.example.com"
														port:3306
													database:@"billing"
													instance:nil
												  sqlitePath:nil
														auth:@"password"
											   transportMode:@"verify-full"
												  serverName:@"billing.example.com"
												 trustPolicy:@"pinned"
										   trustAnchorSha256:@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
													   error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidTrustPolicy);
}

- (void)testTrustAnchorRejectsMalformedDigests {
	NSError *error = nil;
	XCTAssertNil([self mysqlEndpointWithTrustAnchor:@"not-a-digest" error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidTrustAnchor);

	error = nil;
	NSMutableDictionary *dictionary = [[self mysqlEndpoint] portableDictionary].mutableCopy;
	dictionary[@"trustAnchorSha256"] = @42;
	XCTAssertNil([MADEndpointDescriptor descriptorWithPortableDictionary:dictionary error:&error]);
	XCTAssertEqual(error.code, MADEndpointErrorInvalidDictionary);
}

- (void)testEqualityIsFieldByField {
	MADEndpointDescriptor *left = [self mysqlEndpoint];
	MADEndpointDescriptor *right =
		[self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:3306
						  database:@"billing" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"billing.example.com"
					   trustPolicy:@"system"];
	XCTAssertEqualObjects(left, right);
	MADEndpointDescriptor *different =
		[self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:3306
						  database:@"billing" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"billing.example.com"
					   trustPolicy:@"pinned"];
	XCTAssertFalse([left isEqualToEndpoint:different]);
	XCTAssertNotEqualObjects(left, different);
}

- (void)testTransportModeAndServerNameArePartOfTheIdentity {
	MADEndpointDescriptor *verifying = [self mysqlEndpoint];
	MADEndpointDescriptor *chainOnly =
		[self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:3306
						  database:@"billing" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-ca" serverName:@"billing.example.com"
					   trustPolicy:@"system"];
	XCTAssertFalse([verifying isEqualToEndpoint: chainOnly]);
	XCTAssertNotEqualObjects(verifying.endpointSHA256, chainOnly.endpointSHA256);

	MADEndpointDescriptor *anotherName =
		[self descriptorWithDriver:@"mysql" host:@"billing.example.com" port:3306
						  database:@"billing" instance:nil sqlitePath:nil auth:@"password"
					 transportMode:@"verify-full" serverName:@"db.example.com"
					   trustPolicy:@"system"];
	XCTAssertFalse([verifying isEqualToEndpoint: anotherName]);
	XCTAssertNotEqualObjects(verifying.endpointSHA256, anotherName.endpointSHA256);
}

@end
