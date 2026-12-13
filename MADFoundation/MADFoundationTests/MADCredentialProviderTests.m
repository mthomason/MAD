//
//  MADCredentialProviderTests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The provider contract against the in-memory fake, plus the service-map
//  provider's file rules.  Nothing here touches a real Keychain or Credential
//  Manager item.
//

#import <XCTest/XCTest.h>

#import "MADFakeCredentialProvider.h"

#import <MADFoundation/MADCredentialMapProvider.h>
#import <MADFoundation/MADCredentialSecret.h>
#import <MADFoundation/MADEndpointDescriptor.h>
#import <MADFoundation/MADUnavailableCredentialProvider.h>
#if __APPLE__
#import <MADFoundation/MADKeychainCredentialProvider.h>
#endif

#include <stdlib.h>

@interface MADCredentialProviderTests : XCTestCase
@end

@implementation MADCredentialProviderTests

#pragma mark - Helpers

- (MADEndpointDescriptor *)endpointForHost:(NSString *)host {
	NSError *error = nil;
	MADEndpointDescriptor *endpoint =
		[MADEndpointDescriptor descriptorWithDriver:@"mysql" host:host port:3306
										   database:@"billing" instance:nil sqlitePath:nil
											   auth:@"password" transportMode:@"verify-full"
										 serverName:host trustPolicy:@"system" error:&error];
	XCTAssertNotNil(endpoint, @"endpoint error: %@", error);
	return endpoint;
}

- (MADCredentialProfile *)profileWithIdentifier:(NSString *)identifier
									  versionId:(NSString *)versionId
										host:(NSString *)host
									  secretRef:(NSString *)secretRef {
	NSError *error = nil;
	MADCredentialProfile *profile =
		[MADCredentialProfile profileWithIdentifier:identifier label:identifier
										  versionId:versionId enabled:YES auth:@"password"
										   endpoint:[self endpointForHost:host] secretRef:secretRef
											  error:&error];
	XCTAssertNotNil(profile, @"profile error: %@", error);
	return profile;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile {
	NSError *error = nil;
	MADCredentialSecret *secret =
		[MADCredentialSecret secretWithProfileId:profile.identifier
									   versionId:profile.versionId
								  endpointSha256:profile.endpoint.endpointSHA256
											user:@"report_reader"
										password:@"s3cret-one"
										   error:&error];
	XCTAssertNotNil(secret, @"secret error: %@", error);
	return secret;
}

- (NSString *)temporaryDirectory {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
					  [NSString stringWithFormat:@"mad-map-tests-%@", NSUUID.UUID.UUIDString]];
	NSError *error = nil;
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:path
										   withIntermediateDirectories:YES
															attributes:@{ NSFilePosixPermissions : @(0700) }
																 error:&error],
				  @"directory error: %@", error);
	return path;
}

#pragma mark - Fake provider

- (void)testFakeProviderStoreReadDeleteExists {
	MADFakeCredentialProvider *provider = [[MADFakeCredentialProvider alloc] init];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
															 host:@"db.example.com" secretRef:nil];
	MADCredentialSecret *secret = [self secretForProfile:profile];
	NSError *error = nil;

	XCTAssertFalse([provider secretExistsForProfile:profile error:NULL]);
	XCTAssertTrue([provider storeSecret:secret forProfile:profile error:&error], @"store error: %@", error);
	XCTAssertTrue([provider secretExistsForProfile:profile error:&error], @"exists error: %@", error);

	MADCredentialSecret *read = [provider secretForProfile:profile error:&error];
	XCTAssertNotNil(read, @"read error: %@", error);
	XCTAssertEqualObjects(read.user, @"report_reader");
	XCTAssertEqualObjects(read.password, @"s3cret-one");
	XCTAssertEqualObjects(read.endpointSha256, profile.endpoint.endpointSHA256);

	XCTAssertTrue([provider deleteSecretForProfile:profile error:&error], @"delete error: %@", error);
	XCTAssertFalse([provider secretExistsForProfile:profile error:NULL]);
	XCTAssertNil([provider secretForProfile:profile error:NULL]);
	XCTAssertEqual(provider.storeCount, 1);
	XCTAssertEqual(provider.readCount, 2);
	XCTAssertEqual(provider.deleteCount, 1);
}

- (void)testRotationInvalidatesOldVersion {
	MADFakeCredentialProvider *provider = [[MADFakeCredentialProvider alloc] init];
	MADCredentialProfile *versionOne = [self profileWithIdentifier:@"profile" versionId:@"v1"
															   host:@"db.example.com" secretRef:nil];
	NSError *error = nil;
	XCTAssertTrue([provider storeSecret:[self secretForProfile:versionOne]
							 forProfile:versionOne error:&error], @"store error: %@", error);

	MADCredentialProfile *versionTwo = [versionOne profileWithVersionId:@"v2" error:&error];
	XCTAssertNotNil(versionTwo, @"rotate error: %@", error);
	XCTAssertNil([provider secretForProfile:versionTwo error:NULL]);
	XCTAssertFalse([provider secretExistsForProfile:versionTwo error:NULL]);

	XCTAssertTrue([provider storeSecret:[self secretForProfile:versionTwo]
							 forProfile:versionTwo error:&error], @"store error: %@", error);
	XCTAssertEqualObjects([provider secretForProfile:versionTwo error:NULL].versionId, @"v2");
	// The old version's item is still addressable; deleting it is explicit.
	XCTAssertNotNil([provider secretForProfile:versionOne error:NULL]);
	XCTAssertTrue([provider deleteSecretForProfile:versionOne error:&error]);
	XCTAssertNil([provider secretForProfile:versionOne error:NULL]);
	XCTAssertNotNil([provider secretForProfile:versionTwo error:NULL]);
}

- (void)testDisableProfile {
	MADCredentialIndex *index = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com" secretRef:nil];
	MADCredentialIndex *added = [index indexByAddingProfile:profile error:NULL];
	NSError *error = nil;
	MADCredentialIndex *disabled = [added indexBySettingProfileWithIdentifier:@"profile"
																	 enabled:NO error:&error];
	XCTAssertNotNil(disabled, @"disable error: %@", error);
	XCTAssertFalse([disabled profileForIdentifier:@"profile"].isEnabled);
	XCTAssertEqual(disabled.revision, added.revision + 1);
}

- (void)testEndpointMismatchIsRejected {
	MADFakeCredentialProvider *provider = [[MADFakeCredentialProvider alloc] init];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com" secretRef:nil];
	MADEndpointDescriptor *otherEndpoint = [self endpointForHost:@"other.example.com"];
	NSError *error = nil;
	MADCredentialSecret *wrongEndpointSecret =
		[MADCredentialSecret secretWithProfileId:profile.identifier
									   versionId:profile.versionId
								  endpointSha256:otherEndpoint.endpointSHA256
											user:@"report_reader" password:@"s3cret-one" error:&error];
	XCTAssertNotNil(wrongEndpointSecret);

	error = nil;
	XCTAssertFalse([provider storeSecret:wrongEndpointSecret forProfile:profile error:&error]);
	XCTAssertEqual(error.domain, MADCredentialProviderErrorDomain);
	XCTAssertEqual(error.code, MADCredentialProviderErrorInvalidSecret);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey], @"endpoint_mismatch");

	XCTAssertTrue([provider storeSecret:[self secretForProfile:profile] forProfile:profile error:NULL]);
	MADCredentialProfile *movedProfile = [self profileWithIdentifier:@"profile" versionId:@"v1"
																 host:@"other.example.com" secretRef:nil];
	error = nil;
	XCTAssertNil([provider secretForProfile:movedProfile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorInvalidSecret);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey], @"endpoint_mismatch");
}

- (void)testUnavailableFakeProvider {
	MADFakeCredentialProvider *provider = [[MADFakeCredentialProvider alloc] init];
	provider.available = NO;
	provider.unavailableReason = @"locked";
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com" secretRef:nil];
	NSError *error = nil;
	XCTAssertNil([provider secretForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorUnavailable);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey], @"locked");
	error = nil;
	XCTAssertFalse([provider storeSecret:[self secretForProfile:profile] forProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorUnavailable);
	XCTAssertFalse([provider deleteSecretForProfile:profile error:NULL]);
	XCTAssertFalse([provider secretExistsForProfile:profile error:NULL]);
}

- (void)testIndeterminateExistence {
	MADFakeCredentialProvider *provider = [[MADFakeCredentialProvider alloc] init];
	provider.existenceIsIndeterminate = YES;
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com" secretRef:nil];
	NSError *error = nil;
	XCTAssertFalse([provider secretExistsForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorIndeterminate);
}

- (void)testInjectedErrors {
	MADFakeCredentialProvider *provider = [[MADFakeCredentialProvider alloc] init];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com" secretRef:nil];
	NSError *injected = [NSError errorWithDomain:@"test" code:42 userInfo:nil];
	provider.storeError = injected;
	NSError *error = nil;
	XCTAssertFalse([provider storeSecret:[self secretForProfile:profile] forProfile:profile error:&error]);
	XCTAssertEqualObjects(error, injected);
	provider.storeError = nil;
	provider.readError = injected;
	error = nil;
	XCTAssertNil([provider secretForProfile:profile error:&error]);
	XCTAssertEqualObjects(error, injected);
}

- (void)testFakeCapabilities {
	MADFakeCredentialProvider *provider = [[MADFakeCredentialProvider alloc] init];
	NSDictionary *capabilities = provider.capabilities;
	XCTAssertEqualObjects(capabilities[MADCredentialProviderCapabilitySilentReads], @YES);
	XCTAssertEqualObjects(capabilities[MADCredentialProviderCapabilityNative], @NO);
	XCTAssertEqualObjects(capabilities[MADCredentialProviderCapabilityScope], @"user");
	XCTAssertEqualObjects(provider.providerName, @"fake");
}

#pragma mark - Unavailable provider

- (void)testUnavailableProviderContract {
	MADUnavailableCredentialProvider *provider = [[MADUnavailableCredentialProvider alloc] init];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com" secretRef:nil];
	XCTAssertFalse(provider.isAvailable);
	XCTAssertEqualObjects(provider.providerName, @"unavailable");
	XCTAssertNotNil(provider.unavailableReason);
#if defined(__linux__) && !defined(__APPLE__)
	XCTAssertEqualObjects(provider.unavailableReason, @"libsecret_absent");
#else
	XCTAssertEqualObjects(provider.unavailableReason, @"no_native_provider");
#endif
	XCTAssertEqualObjects(provider.capabilities[MADCredentialProviderCapabilityNative], @NO);
	NSError *error = nil;
	XCTAssertNil([provider secretForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorUnavailable);
	XCTAssertFalse([provider storeSecret:[self secretForProfile:profile] forProfile:profile error:NULL]);
	XCTAssertFalse([provider deleteSecretForProfile:profile error:NULL]);
	XCTAssertFalse([provider secretExistsForProfile:profile error:NULL]);
}

#pragma mark - Service map

- (MADCredentialIndex *)serviceIndexWithProfile:(MADCredentialProfile *)profile {
	return [MADCredentialIndex indexWithScope:MADCredentialIndexScopeService revision:1
									 profiles:@[ profile ] bindings:@[] error:NULL];
}

- (void)writeSecret:(MADCredentialSecret *)secret
			 toFile:(NSString *)fileName
		 directory:(NSString *)directory
			permissions:(NSUInteger)permissions {
	NSString *path = [directory stringByAppendingPathComponent:fileName];
	NSError *error = nil;
	NSData *data = [secret envelopeDataWithError:&error];
	XCTAssertNotNil(data, @"envelope error: %@", error);
	XCTAssertTrue([[NSFileManager defaultManager] createFileAtPath:path contents:data
														 attributes:@{ NSFilePosixPermissions : @(permissions) }],
				  @"write failed");
	[[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @(permissions) }
									 ofItemAtPath:path error:NULL];
}

- (void)testServiceMapProviderReadsEnvelope {
	NSString *directory = [self temporaryDirectory];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com"
													  secretRef:@"billing-production"];
	MADCredentialSecret *secret = [self secretForProfile:profile];
	[self writeSecret:secret toFile:@"billing-production" directory:directory permissions:0600];

	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:[self serviceIndexWithProfile:profile]
									credentialDirectory:directory];
	XCTAssertTrue(provider.isAvailable);
	XCTAssertEqualObjects(provider.providerName, @"service-map");
	XCTAssertEqualObjects(provider.capabilities[MADCredentialProviderCapabilityScope], @"service");
	XCTAssertFalse([provider.capabilities[MADCredentialProviderCapabilityNative] boolValue]);

	NSError *error = nil;
	XCTAssertTrue([provider secretExistsForProfile:profile error:&error], @"exists error: %@", error);
	MADCredentialSecret *read = [provider secretForProfile:profile error:&error];
	XCTAssertNotNil(read, @"read error: %@", error);
	XCTAssertEqualObjects(read.user, @"report_reader");
	XCTAssertEqualObjects(read.password, @"s3cret-one");
}

- (void)testServiceMapProviderMissingFileIsAbsent {
	NSString *directory = [self temporaryDirectory];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com"
													  secretRef:@"missing-file"];
	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:[self serviceIndexWithProfile:profile]
									credentialDirectory:directory];
	NSError *error = nil;
	XCTAssertFalse([provider secretExistsForProfile:profile error:NULL]);
	XCTAssertNil([provider secretForProfile:profile error:&error]);
	XCTAssertNil(error);
}

- (void)testServiceMapProviderRejectsInsecureFile {
	NSString *directory = [self temporaryDirectory];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com"
													  secretRef:@"shared-file"];
	[self writeSecret:[self secretForProfile:profile] toFile:@"shared-file"
												  directory:directory permissions:0644];
	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:[self serviceIndexWithProfile:profile]
									credentialDirectory:directory];
	NSError *error = nil;
	XCTAssertFalse([provider secretExistsForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorInvalidSecret);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey], @"secret_file_permissions");
}

- (void)testServiceMapProviderRejectsSymlink {
	NSString *directory = [self temporaryDirectory];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com"
													  secretRef:@"linked-file"];
	NSString *target = [directory stringByAppendingPathComponent:@"target-file"];
	[self writeSecret:[self secretForProfile:profile] toFile:@"target-file"
												  directory:directory permissions:0600];
	NSString *link = [directory stringByAppendingPathComponent:@"linked-file"];
	NSError *error = nil;
	XCTAssertTrue([[NSFileManager defaultManager] createSymbolicLinkAtPath:link
													 withDestinationPath:target error:&error],
				  @"symlink error: %@", error);
	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:[self serviceIndexWithProfile:profile]
									credentialDirectory:directory];
	error = nil;
	XCTAssertNil([provider secretForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorInvalidSecret);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey], @"secret_file_symlink");
}

- (void)testServiceMapProviderRejectsHardLink {
	NSString *directory = [self temporaryDirectory];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com"
													  secretRef:@"hard-linked-file"];
	[self writeSecret:[self secretForProfile:profile] toFile:@"original-file"
												  directory:directory permissions:0600];
	NSError *error = nil;
	XCTAssertTrue([[NSFileManager defaultManager] linkItemAtPath:
				   [directory stringByAppendingPathComponent:@"original-file"]
														 toPath:[directory stringByAppendingPathComponent:@"hard-linked-file"]
															error:&error],
				  @"hard link error: %@", error);
	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:[self serviceIndexWithProfile:profile]
									credentialDirectory:directory];
	error = nil;
	XCTAssertNil([provider secretForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorInvalidSecret);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey], @"secret_file_hard_link");
}

- (void)testServiceMapProviderIsReadOnly {
	NSString *directory = [self temporaryDirectory];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com"
													  secretRef:@"billing-production"];
	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:[self serviceIndexWithProfile:profile]
									credentialDirectory:directory];
	NSError *error = nil;
	XCTAssertFalse([provider storeSecret:[self secretForProfile:profile] forProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorReadOnly);
	error = nil;
	XCTAssertFalse([provider deleteSecretForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorReadOnly);
}

- (void)testServiceMapProviderRequiresServiceScope {
	NSString *directory = [self temporaryDirectory];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" versionId:@"v1"
														   host:@"db.example.com" secretRef:nil];
	MADCredentialIndex *userIndex = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser];
	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:userIndex credentialDirectory:directory];
	XCTAssertFalse(provider.isAvailable);
	XCTAssertEqualObjects(provider.unavailableReason, @"index_scope_not_service");
	NSError *error = nil;
	XCTAssertNil([provider secretForProfile:profile error:&error]);
	XCTAssertEqual(error.code, MADCredentialProviderErrorUnavailable);
}

- (void)testSystemdCredentialsDirectoryConvenience {
	MADCredentialIndex *index = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeService];
	unsetenv("CREDENTIALS_DIRECTORY");
	NSError *error = nil;
	XCTAssertNil([[MADCredentialMapProvider alloc] initWithIndex:index
						 systemdCredentialsDirectoryWithError:&error]);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey], @"credentials_directory_unset");

	setenv("CREDENTIALS_DIRECTORY", "relative/path", 1);
	error = nil;
	XCTAssertNil([[MADCredentialMapProvider alloc] initWithIndex:index
						 systemdCredentialsDirectoryWithError:&error]);
	XCTAssertEqualObjects(error.userInfo[MADCredentialProviderReasonErrorKey],
						  @"credentials_directory_not_absolute");

	NSString *directory = [self temporaryDirectory];
	setenv("CREDENTIALS_DIRECTORY", directory.fileSystemRepresentation, 1);
	MADCredentialMapProvider *provider =
		[[MADCredentialMapProvider alloc] initWithIndex:index
					systemdCredentialsDirectoryWithError:&error];
	XCTAssertNotNil(provider, @"provider error: %@", error);
	XCTAssertEqualObjects(provider.credentialDirectory, directory);
	unsetenv("CREDENTIALS_DIRECTORY");
}

#if __APPLE__
/// Exercises the real Keychain with an isolated service namespace, then
/// removes every synthetic item in a finally block.  No personal item is
/// enumerated or opened.
- (void)testKeychainProviderSyntheticEnvelopeLifecycle {
	NSString *service = [NSString stringWithFormat: @"com.everydayapps.mad.tests.%@", NSUUID.UUID.UUIDString];
	MADKeychainCredentialProvider *provider =
		[[MADKeychainCredentialProvider alloc] initWithService: service];
	XCTAssertTrue(provider.isAvailable, @"%@", provider.unavailableReason);
	XCTAssertEqualObjects(provider.capabilities[MADCredentialProviderCapabilityScope], @"user");

	NSString *identifier = NSUUID.UUID.UUIDString;
	MADCredentialProfile *profile = [self profileWithIdentifier: identifier
													   versionId: NSUUID.UUID.UUIDString
															host: @"synthetic.invalid"
													   secretRef: nil];
	MADCredentialSecret *secret = [self secretForProfile: profile];
	@try {
		NSError *error = nil;
		BOOL deleted = [provider deleteSecretForProfile: profile error: &error];
		if (!deleted && [error.userInfo[MADCredentialProviderStatusErrorKey] integerValue] == -34018) {
			XCTSkip(@"The unsigned test bundle has no Keychain entitlement; the CLI credential suite exercises the native provider.");
		}
		XCTAssertTrue(deleted, @"delete absent: %@", error);
		XCTAssertFalse([provider secretExistsForProfile: profile error: &error],
					   @"exists after delete: %@", error);
		XCTAssertNil([provider secretForProfile: profile error: &error],
					 @"read absent: %@", error);

		XCTAssertTrue([provider storeSecret: secret forProfile: profile error: &error],
					  @"store: %@", error);
		XCTAssertTrue([provider secretExistsForProfile: profile error: &error],
					  @"exists: %@", error);
		MADCredentialSecret *read = [provider secretForProfile: profile error: &error];
		XCTAssertNotNil(read, @"read: %@", error);
		XCTAssertEqualObjects(read.user, @"report_reader");
		XCTAssertEqualObjects(read.password, @"s3cret-one");
		XCTAssertEqualObjects(read.endpointSha256, profile.endpoint.endpointSHA256);

		MADCredentialProfile *other = [self profileWithIdentifier: NSUUID.UUID.UUIDString
													   versionId: NSUUID.UUID.UUIDString
															host: @"other.invalid" secretRef: nil];
		XCTAssertFalse([provider storeSecret: secret forProfile: other error: &error]);
		XCTAssertEqual(error.code, MADCredentialProviderErrorInvalidSecret);

		XCTAssertTrue([provider deleteSecretForProfile: profile error: &error],
					  @"delete: %@", error);
		XCTAssertFalse([provider secretExistsForProfile: profile error: &error]);
		XCTAssertNil([provider secretForProfile: profile error: &error]);
		XCTAssertTrue([provider deleteSecretForProfile: profile error: &error],
					  @"delete absent is success: %@", error);
	} @finally {
		[provider deleteSecretForProfile: profile error: NULL];
	}
}
#endif

@end
