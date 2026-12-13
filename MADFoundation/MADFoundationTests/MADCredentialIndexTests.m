//
//  MADCredentialIndexTests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The version-2 credential index: JSON round trips, strict decoding, the
//  duplicate and dangling checks, service-scope validation, revisions, and the
//  store's compare-and-swap write.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADCredentialBinding.h>
#import <MADFoundation/MADCredentialIndex.h>
#import <MADFoundation/MADCredentialIndexStore.h>
#import <MADFoundation/MADCredentialProfile.h>
#import <MADFoundation/MADEndpointDescriptor.h>

@interface MADCredentialIndexTests : XCTestCase
@end

@implementation MADCredentialIndexTests

#pragma mark - Helpers

- (MADEndpointDescriptor *)endpointForHost:(NSString *)host database:(NSString *)database {
	NSError *error = nil;
	MADEndpointDescriptor *endpoint =
		[MADEndpointDescriptor descriptorWithDriver:@"mysql" host:host port:3306
										   database:database instance:nil sqlitePath:nil
											   auth:@"password" transportMode:@"verify-full"
										 serverName:host trustPolicy:@"system" error:&error];
	XCTAssertNotNil(endpoint, @"endpoint error: %@", error);
	return endpoint;
}

- (MADCredentialProfile *)profileWithIdentifier:(NSString *)identifier
										  label:(NSString *)label
									  versionId:(NSString *)versionId
									  secretRef:(NSString *)secretRef {
	NSError *error = nil;
	MADCredentialProfile *profile =
		[MADCredentialProfile profileWithIdentifier:identifier label:label
										  versionId:versionId enabled:YES
											   auth:@"password"
										   endpoint:[self endpointForHost:@"db.example.com" database:@"billing"]
										  secretRef:secretRef error:&error];
	XCTAssertNotNil(profile, @"profile error: %@", error);
	return profile;
}

- (MADCredentialBinding *)bindingWithKind:(MADCredentialBindingKind)kind
									 path:(NSString *)path
								sourceKey:(id)sourceKey
								  profile:(MADCredentialProfile *)profile {
	NSError *error = nil;
	MADCredentialBinding *binding =
		[MADCredentialBinding bindingWithKind:kind canonicalPath:path sourceKey:sourceKey
							 expectedEndpoint:profile.endpoint profileId:profile.identifier
							 definitionSha256:nil error:&error];
	XCTAssertNotNil(binding, @"binding error: %@", error);
	return binding;
}

- (NSURL *)temporaryIndexURL {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
						   [NSString stringWithFormat:@"mad-credential-tests-%@", NSUUID.UUID.UUIDString]];
	return [[NSURL fileURLWithPath:directory isDirectory:YES]
			URLByAppendingPathComponent:@"credentials-v2/index.json"];
}

#pragma mark - Model round trips

- (void)testProfileRoundTrip {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"3f2a-profile" label:@"Billing production"
													  versionId:@"v1" secretRef:@"billing-prod"];
	NSDictionary *dictionary = [profile portableDictionary];
	NSError *error = nil;
	MADCredentialProfile *decoded =
		[MADCredentialProfile profileWithPortableDictionary:dictionary error:&error];
	XCTAssertNotNil(decoded, @"decode error: %@", error);
	XCTAssertEqualObjects(decoded.identifier, profile.identifier);
	XCTAssertEqualObjects(decoded.label, profile.label);
	XCTAssertEqualObjects(decoded.versionId, profile.versionId);
	XCTAssertEqualObjects(decoded.auth, profile.auth);
	XCTAssertTrue(decoded.isEnabled);
	XCTAssertEqualObjects(decoded.secretRef, profile.secretRef);
	XCTAssertTrue([decoded.endpoint isEqualToEndpoint:profile.endpoint]);
}

- (void)testProfileRejectsMismatchedAuthAndBadSecretRef {
	NSError *error = nil;
	MADEndpointDescriptor *endpoint = [self endpointForHost:@"db.example.com" database:@"billing"];
	XCTAssertNil([MADCredentialProfile profileWithIdentifier:@"profile" label:@"Label"
												   versionId:@"v1" enabled:YES auth:@"none"
													endpoint:endpoint secretRef:nil error:&error]);
	XCTAssertEqual(error.code, MADCredentialProfileErrorAuthMismatch);

	error = nil;
	XCTAssertNil([MADCredentialProfile profileWithIdentifier:@"profile" label:@"Label"
												   versionId:@"v1" enabled:YES auth:@"password"
													endpoint:endpoint secretRef:@"../secret" error:&error]);
	XCTAssertEqual(error.code, MADCredentialProfileErrorInvalidSecretRef);
}

- (void)testBindingRoundTrip {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Label"
													  versionId:@"v1" secretRef:nil];
	MADCredentialBinding *binding = [self bindingWithKind:MADCredentialBindingKindDocument
													 path:@"/srv/reports/ledger.mad"
												sourceKey:@2 profile:profile];
	NSDictionary *dictionary = [binding portableDictionary];
	NSError *error = nil;
	MADCredentialBinding *decoded =
		[MADCredentialBinding bindingWithPortableDictionary:dictionary error:&error];
	XCTAssertNotNil(decoded, @"decode error: %@", error);
	XCTAssertEqual(decoded.kind, MADCredentialBindingKindDocument);
	XCTAssertEqualObjects(decoded.canonicalPath, @"/srv/reports/ledger.mad");
	XCTAssertEqualObjects(decoded.sourceKey, @2);
	XCTAssertEqualObjects(decoded.profileId, @"profile");
	XCTAssertNil(decoded.definitionSha256);
	XCTAssertTrue([decoded.expectedEndpoint isEqualToEndpoint:binding.expectedEndpoint]);
	XCTAssertEqualObjects(decoded.bindingKey, binding.bindingKey);
}

- (void)testBindingKindsRequireTheRightSourceKeyType {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Label"
													  versionId:@"v1" secretRef:nil];
	NSError *error = nil;
	XCTAssertNil([MADCredentialBinding bindingWithKind:MADCredentialBindingKindDocument
										  canonicalPath:@"/a.mad" sourceKey:@"2"
									   expectedEndpoint:profile.endpoint profileId:profile.identifier
									   definitionSha256:nil error:&error]);
	XCTAssertEqual(error.code, MADCredentialBindingErrorInvalidSourceKey);

	error = nil;
	XCTAssertNil([MADCredentialBinding bindingWithKind:MADCredentialBindingKindSources
										  canonicalPath:@"/a.mad" sourceKey:@2
									   expectedEndpoint:profile.endpoint profileId:profile.identifier
									   definitionSha256:nil error:&error]);
	XCTAssertEqual(error.code, MADCredentialBindingErrorInvalidSourceKey);
}

- (void)testCanonicalPath {
	NSError *error = nil;
	XCTAssertEqualObjects([MADCredentialBinding canonicalPathForPath:@"/a//b/./c.mad" error:&error],
						  @"/a/b/c.mad");
	XCTAssertNil(error);
	XCTAssertNil([MADCredentialBinding canonicalPathForPath:@"relative/c.mad" error:&error]);
	XCTAssertEqual(error.code, MADCredentialBindingErrorInvalidPath);
	error = nil;
	XCTAssertNil([MADCredentialBinding canonicalPathForPath:@"/a/../b.mad" error:&error]);
	XCTAssertEqual(error.code, MADCredentialBindingErrorInvalidPath);
	error = nil;
	XCTAssertNil([MADCredentialBinding canonicalPathForPath:@"/a/" error:&error]);
	XCTAssertEqual(error.code, MADCredentialBindingErrorInvalidPath);
}

- (void)testIndexJSONRoundTrip {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile-a" label:@"Billing"
													  versionId:@"v1" secretRef:nil];
	MADCredentialBinding *binding = [self bindingWithKind:MADCredentialBindingKindSources
													 path:@"/srv/sources.json"
												sourceKey:@"billing" profile:profile];
	NSError *error = nil;
	MADCredentialIndex *index =
		[MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser revision:7
								  profiles:@[ profile ] bindings:@[ binding ] error:&error];
	XCTAssertNotNil(index, @"index error: %@", error);
	NSData *data = [index indexDataWithError:&error];
	XCTAssertNotNil(data, @"encode error: %@", error);
	MADCredentialIndex *decoded = [MADCredentialIndex indexWithData:data error:&error];
	XCTAssertNotNil(decoded, @"decode error: %@", error);
	XCTAssertEqual(decoded.version, 2);
	XCTAssertEqual(decoded.revision, 7);
	XCTAssertEqual(decoded.scope, MADCredentialIndexScopeUser);
	XCTAssertEqual(decoded.profiles.count, 1);
	XCTAssertEqual(decoded.bindings.count, 1);

	XCTAssertNotNil([decoded profileForIdentifier:@"profile-a"]);
	XCTAssertNotNil([decoded profileForLabel:@"Billing"]);
	XCTAssertNotNil([decoded bindingForKey:binding.bindingKey]);
	XCTAssertNotNil([decoded bindingForKind:MADCredentialBindingKindSources
							   canonicalPath:@"/srv/sources.json" sourceKey:@"billing"]);
	XCTAssertEqual([decoded bindingsForProfileIdentifier:@"profile-a"].count, 1);
}

#pragma mark - Strict decoding

- (MADCredentialIndex *)userIndexWithProfiles:(NSArray<MADCredentialProfile *> *)profiles
									 bindings:(NSArray<MADCredentialBinding *> *)bindings {
	return [MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser revision:1
									 profiles:profiles bindings:bindings error:NULL];
}

- (void)testDuplicateProfileIdentifierRejected {
	MADCredentialProfile *first = [self profileWithIdentifier:@"same" label:@"First"
													versionId:@"v1" secretRef:nil];
	MADCredentialProfile *second = [self profileWithIdentifier:@"same" label:@"Second"
													 versionId:@"v1" secretRef:nil];
	NSArray *profiles = @[ first, second ];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser revision:1
										   profiles:profiles bindings:@[] error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorDuplicateProfileIdentifier);
}

- (void)testDuplicateProfileLabelRejected {
	MADCredentialProfile *first = [self profileWithIdentifier:@"one" label:@"Same label"
													versionId:@"v1" secretRef:nil];
	MADCredentialProfile *second = [self profileWithIdentifier:@"two" label:@"Same label"
													 versionId:@"v1" secretRef:nil];
	NSArray *profiles = @[ first, second ];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser revision:1
										   profiles:profiles bindings:@[] error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorDuplicateProfileLabel);
}

- (void)testDuplicateBindingKeyRejected {
	MADCredentialProfile *first = [self profileWithIdentifier:@"one" label:@"One"
													versionId:@"v1" secretRef:nil];
	MADCredentialProfile *second = [self profileWithIdentifier:@"two" label:@"Two"
													 versionId:@"v1" secretRef:nil];
	MADCredentialBinding *a = [self bindingWithKind:MADCredentialBindingKindSources
											   path:@"/srv/sources.json" sourceKey:@"billing" profile:first];
	MADCredentialBinding *b = [self bindingWithKind:MADCredentialBindingKindSources
											   path:@"/srv/sources.json" sourceKey:@"billing" profile:second];
	NSArray *profiles = @[ first, second ];
	NSArray *bindings = @[ a, b ];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser revision:1
										   profiles:profiles bindings:bindings error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorDuplicateBinding);
}

- (void)testDanglingProfileReferenceRejected {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:nil];
	MADCredentialBinding *binding = [self bindingWithKind:MADCredentialBindingKindSources
													 path:@"/srv/sources.json"
												sourceKey:@"billing" profile:profile];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser revision:1
										   profiles:@[] bindings:@[ binding ] error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorDanglingProfileReference);
}

- (void)testSerializedDuplicateProfileIsRejected {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:nil];
	NSDictionary *profileDictionary = [profile portableDictionary];
	NSDictionary *duplicate = @{
		@"version" : @2,
		@"revision" : @1,
		@"scope" : @"user",
		@"profiles" : @[ profileDictionary, profileDictionary ],
		@"bindings" : @[],
	};
	NSData *duplicateData = [NSJSONSerialization dataWithJSONObject:duplicate options:0 error:NULL];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithData:duplicateData error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorDuplicateProfileIdentifier);
}

- (void)testUnknownIndexFieldsAreRejected {
	MADCredentialIndex *index = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser];
	NSData *indexData = [index indexDataWithError:NULL];
	NSMutableDictionary *dictionary =
		[[NSJSONSerialization JSONObjectWithData:indexData options:0 error:NULL] mutableCopy];
	dictionary[@"extra"] = @YES;
	NSData *data = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:NULL];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithData:data error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorInvalidJSON);
}

#pragma mark - Service scope

- (void)testServiceScopeRequiresSecretRef {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:nil];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithScope:MADCredentialIndexScopeService revision:1
										   profiles:@[ profile ] bindings:@[] error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorServiceScopeSecretRef);
}

- (void)testServiceScopeAcceptsOneValidFileName {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:@"billing-production"];
	NSError *error = nil;
	MADCredentialIndex *index =
		[MADCredentialIndex indexWithScope:MADCredentialIndexScopeService revision:1
								  profiles:@[ profile ] bindings:@[] error:&error];
	XCTAssertNotNil(index, @"index error: %@", error);
	XCTAssertEqual(index.scope, MADCredentialIndexScopeService);
}

- (void)testUserScopeRejectsSecretRef {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:@"billing-production"];
	NSError *error = nil;
	XCTAssertNil([MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser revision:1
										   profiles:@[ profile ] bindings:@[] error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorServiceScopeSecretRef);
}

#pragma mark - Mutations

- (void)testMutationsKeepRevisionCoherent {
	MADCredentialIndex *index = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:nil];
	NSError *error = nil;

	MADCredentialIndex *added = [index indexByAddingProfile:profile error:&error];
	XCTAssertNotNil(added, @"add error: %@", error);
	XCTAssertEqual(added.revision, 1);

	MADCredentialBinding *binding = [self bindingWithKind:MADCredentialBindingKindDocument
													 path:@"/srv/ledger.mad" sourceKey:@2 profile:profile];
	MADCredentialIndex *linked = [added indexByLinkingBinding:binding error:&error];
	XCTAssertNotNil(linked, @"link error: %@", error);
	XCTAssertEqual(linked.revision, 2);
	XCTAssertNotNil([linked bindingForKey:binding.bindingKey]);

	MADCredentialIndex *rotated = [linked indexByRotatingProfileWithIdentifier:@"profile"
																	 versionId:@"v2" error:&error];
	XCTAssertNotNil(rotated, @"rotate error: %@", error);
	XCTAssertEqual(rotated.revision, 3);
	XCTAssertEqualObjects([rotated profileForIdentifier:@"profile"].versionId, @"v2");
	XCTAssertEqual(rotated.bindings.count, 1);

	MADCredentialIndex *disabled = [rotated indexBySettingProfileWithIdentifier:@"profile"
																		enabled:NO error:&error];
	XCTAssertNotNil(disabled, @"disable error: %@", error);
	XCTAssertEqual(disabled.revision, 4);
	XCTAssertFalse([disabled profileForIdentifier:@"profile"].isEnabled);
	XCTAssertEqualObjects([disabled indexBySettingProfileWithIdentifier:@"profile"
																enabled:NO error:&error],
						  disabled);

	MADCredentialIndex *removed = [disabled indexByRemovingBindingForKey:binding.bindingKey
																   error:&error];
	XCTAssertNotNil(removed, @"remove error: %@", error);
	XCTAssertEqual(removed.revision, 5);
	XCTAssertEqual(removed.bindings.count, 0);

	MADCredentialIndex *deleted = [removed indexByDeletingProfileWithIdentifier:@"profile"
																		  error:&error];
	XCTAssertNotNil(deleted, @"delete error: %@", error);
	XCTAssertEqual(deleted.revision, 6);
	XCTAssertEqual(deleted.profiles.count, 0);
}

- (void)testLinkingRequiresMatchingEndpoint {
	MADCredentialIndex *index = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser];
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:nil];
	MADCredentialIndex *added = [index indexByAddingProfile:profile error:NULL];
	MADEndpointDescriptor *other = [self endpointForHost:@"other.example.com" database:@"billing"];
	NSError *error = nil;
	MADCredentialBinding *binding =
		[MADCredentialBinding bindingWithKind:MADCredentialBindingKindSources
								canonicalPath:@"/srv/sources.json" sourceKey:@"billing"
							expectedEndpoint:other profileId:@"profile" definitionSha256:nil
										error:&error];
	XCTAssertNotNil(binding);
	XCTAssertNil([added indexByLinkingBinding:binding error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorEndpointMismatch);
}

- (void)testMutationFailures {
	MADCredentialIndex *index = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser];
	NSError *error = nil;
	XCTAssertNil([index indexBySettingProfileWithIdentifier:@"missing" enabled:NO error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorProfileNotFound);
	error = nil;
	XCTAssertNil([index indexByRemovingBindingForKey:@"none" error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorBindingNotFound);
}

- (void)testBindingLimit {
	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:nil];
	NSMutableArray<MADCredentialBinding *> *bindings = [NSMutableArray array];
	for (NSUInteger i = 1; i <= MADCredentialIndexMaximumBindings; i++) {
		MADCredentialBinding *binding =
			[self bindingWithKind:MADCredentialBindingKindDocument
							 path:[NSString stringWithFormat:@"/srv/report-%lu.mad", (unsigned long)i]
						sourceKey:@1 profile:profile];
		[bindings addObject:binding];
	}
	NSError *error = nil;
	MADCredentialIndex *full = [MADCredentialIndex indexWithScope:MADCredentialIndexScopeUser
														 revision:1 profiles:@[ profile ]
														 bindings:bindings error:&error];
	XCTAssertNotNil(full, @"index error: %@", error);
	MADCredentialBinding *extra =
		[self bindingWithKind:MADCredentialBindingKindDocument path:@"/srv/one-more.mad"
					sourceKey:@1 profile:profile];
	XCTAssertNil([full indexByLinkingBinding:extra error:&error]);
	XCTAssertEqual(error.code, MADCredentialIndexErrorLimitExceeded);
}

#pragma mark - Store

- (void)testMissingIndexReturnsNilWithoutError {
	MADCredentialIndexStore *store =
		[[MADCredentialIndexStore alloc] initWithIndexURL:[self temporaryIndexURL]];
	NSError *error = nil;
	XCTAssertNil([store loadIndexWithError:&error]);
	XCTAssertNil(error);
}

- (void)testSaveLoadAndRevisionCAS {
	MADCredentialIndexStore *store =
		[[MADCredentialIndexStore alloc] initWithIndexURL:[self temporaryIndexURL]];
	MADCredentialIndex *empty = [MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser];
	NSError *error = nil;
	XCTAssertTrue([store saveIndex:empty expectedRevision:0 error:&error], @"save error: %@", error);

	MADCredentialIndex *loaded = [store loadIndexWithError:&error];
	XCTAssertNotNil(loaded, @"load error: %@", error);
	XCTAssertEqual(loaded.revision, 0);

	MADCredentialProfile *profile = [self profileWithIdentifier:@"profile" label:@"Profile"
													  versionId:@"v1" secretRef:nil];
	MADCredentialIndex *revisionOne = [loaded indexByAddingProfile:profile error:&error];
	XCTAssertNotNil(revisionOne);
	XCTAssertTrue([store saveIndex:revisionOne expectedRevision:0 error:&error], @"save error: %@", error);

	loaded = [store loadIndexWithError:&error];
	XCTAssertEqual(loaded.revision, 1);
	XCTAssertEqual(loaded.profiles.count, 1);

	error = nil;
	XCTAssertFalse([store saveIndex:revisionOne expectedRevision:0 error:&error]);
	XCTAssertEqual(error.domain, MADCredentialIndexStoreErrorDomain);
	XCTAssertEqual(error.code, MADCredentialIndexStoreErrorRevisionConflict);
	XCTAssertEqualObjects(error.userInfo[MADCredentialIndexStoreExpectedRevisionErrorKey], @0);
	XCTAssertEqualObjects(error.userInfo[MADCredentialIndexStoreActualRevisionErrorKey], @1);

	MADCredentialIndex *revisionTwo = [loaded indexByAddingProfile:
		[self profileWithIdentifier:@"profile-two" label:@"Profile two"
						  versionId:@"v1" secretRef:nil] error:&error];
	XCTAssertTrue([store saveIndex:revisionTwo expectedRevision:1 error:&error], @"save error: %@", error);
	XCTAssertEqual([store loadIndexWithError:&error].revision, 2);
}

- (void)testStorePermissions {
	MADCredentialIndexStore *store =
		[[MADCredentialIndexStore alloc] initWithIndexURL:[self temporaryIndexURL]];
	NSError *error = nil;
	XCTAssertTrue([store saveIndex:[MADCredentialIndex emptyIndexWithScope:MADCredentialIndexScopeUser]
					expectedRevision:0 error:&error], @"save error: %@", error);
#if !defined(_WIN32)
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *indexPath = store.indexURL.path;
	NSString *directory = [indexPath stringByDeletingLastPathComponent];
	NSDictionary *directoryAttributes = [fileManager attributesOfItemAtPath:directory error:&error];
	XCTAssertNotNil(directoryAttributes, @"attributes error: %@", error);
	XCTAssertEqual([directoryAttributes[NSFilePosixPermissions] unsignedShortValue] & 0777, 0700);
	NSDictionary *fileAttributes = [fileManager attributesOfItemAtPath:indexPath error:&error];
	XCTAssertNotNil(fileAttributes, @"attributes error: %@", error);
	XCTAssertEqual([fileAttributes[NSFilePosixPermissions] unsignedShortValue] & 0777, 0600);
#endif
}

- (void)testMalformedIndexIsRejected {
	MADCredentialIndexStore *store =
		[[MADCredentialIndexStore alloc] initWithIndexURL:[self temporaryIndexURL]];
	NSString *indexPath = store.indexURL.path;
	NSString *directory = [indexPath stringByDeletingLastPathComponent];
	NSError *error = nil;
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:directory
										   withIntermediateDirectories:YES attributes:nil error:&error]);
	XCTAssertTrue([@"not json" writeToFile:indexPath atomically:YES
								  encoding:NSUTF8StringEncoding error:&error]);
#if !defined(_WIN32)
	// The store refuses an index other users can read before it parses it; the
	// file this test writes is deliberately malformed, not deliberately shared.
	XCTAssertTrue([[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions: @(0600) }
													ofItemAtPath:indexPath error:&error], @"attributes error: %@", error);
#endif
	XCTAssertNil([store loadIndexWithError:&error]);
	XCTAssertEqual(error.domain, MADCredentialIndexStoreErrorDomain);
	XCTAssertEqual(error.code, MADCredentialIndexStoreErrorInvalidIndex);
}

@end
