//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublicationIntegrityTests.m
//  MAD
//
//  Focused coverage for the shared publication lock/pin contract and the
//  parameter declaration/value identity used by version-2 generation receipts.
//

#import <XCTest/XCTest.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLDocumentPersistence.h>

@interface MADPITestCacheDocument : MADHeadlessDocument
@property (nonatomic, copy) NSURL *testCacheURL;
@end

@implementation MADPITestCacheDocument
@synthesize testCacheURL = _testCacheURL;
- (NSURL *)urlDataTableCache {
	return _testCacheURL;
}
@end

@interface MADPublicationIntegrityTests : XCTestCase
@end

@implementation MADPublicationIntegrityTests

- (MADQLStatement *)parameterStatement {
	NSString *text =
		@"PARAMETER i INTEGER NULL;\n"
		@"PARAMETER n DECIMAL(10, 2) NULL;\n"
		@"PARAMETER t TEXT NULL;\n"
		@"PARAMETER b BOOLEAN NULL;\n"
		@"PARAMETER d DATE NULL;\n"
		@"PARAMETER tm TIME NULL;\n"
		@"PARAMETER ts TIMESTAMP NULL;\n"
		@"PARAMETER tz TIMESTAMPTZ NULL;\n"
		@"SELECT :i AS i FROM alpha.Orders AS o;";
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	XCTAssertTrue(parsed.succeeded, @"%@", parsed.diagnostics);
	return parsed.statement;
}

- (NSDictionary<NSString *, id> *)baseValues {
	return @{
		@"i": @0,
		@"n": @"0.00",
		@"t": @"",
		@"b": @NO,
		@"d": @"2026-02-28",
		@"tm": @"23:59:59.120",
		@"ts": @"2026-02-28T23:59:59.000",
		@"tz": @"2026-02-28T23:59:59+05:30",
	};
}

- (void)testParameterIdentityCanonicalizationAndDistinctions {
	MADQLStatement *statement = [self parameterStatement];
	XCTAssertNotNil(statement);
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-param-identity-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL: directory
													withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSError *error = nil;
	NSDictionary *normalized = nil;
	XCTAssertTrue(MADPublicationNormalizeParameterValues(statement.parameters, [self baseValues], YES, &normalized, &error), @"%@", error);
	XCTAssertEqualObjects(normalized[@"n"], @"0.00");
	XCTAssertEqualObjects(normalized[@"tm"], @"23:59:59.12");
	XCTAssertEqualObjects(normalized[@"ts"], @"2026-02-28T23:59:59");
	XCTAssertEqualObjects(normalized[@"tz"], @"2026-02-28T18:29:59Z");
	MADPublicationParameterIdentity *first = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, normalized, directory, YES, YES, &error);
	XCTAssertNotNil(first, @"%@", error);
	XCTAssertTrue(first.parameterized);
	XCTAssertEqualObjects(first.valueFingerprint[@"scheme"], @"MAD-PARAM-VALUES-V1");
	XCTAssertEqualObjects(first.valueFingerprint[@"algorithm"], @"hmac-sha256");
	XCTAssertEqual([first.valueFingerprint allKeys].count, (NSUInteger)4);
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:
		[directory.path stringByAppendingPathComponent: @".publication-param.key"] error: NULL];
	XCTAssertEqual([attributes[NSFilePosixPermissions] unsignedShortValue] & 077, 0);

	// Equivalent spellings canonicalize to the same keyed fingerprint.
	NSMutableDictionary *equivalent = [[self baseValues] mutableCopy];
	equivalent[@"n"] = @"000.00";
	equivalent[@"tm"] = @"23:59:59.12";
	equivalent[@"ts"] = @"2026-02-28T23:59:59";
	equivalent[@"tz"] = @"2026-02-28T18:29:59Z";
	NSDictionary *equivalentNormalized = nil;
	XCTAssertTrue(MADPublicationNormalizeParameterValues(statement.parameters, equivalent, YES,
																	  &equivalentNormalized, &error), @"%@", error);
	MADPublicationParameterIdentity *same = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, equivalentNormalized, directory, NO, YES, &error);
	XCTAssertNotNil(same, @"%@", error);
	XCTAssertEqualObjects(first.valueFingerprint[@"digest"], same.valueFingerprint[@"digest"]);
	XCTAssertEqualObjects(first.declarationDigest, same.declarationDigest);

	// NULL, empty text, zero, false and a changed decimal are distinct.
	for (NSString *key in @[@"i", @"n", @"t", @"b", @"tz"]) {
		NSMutableDictionary *changed = [[self baseValues] mutableCopy];
		if ([key isEqualToString: @"i"]) changed[key] = @1;
		else if ([key isEqualToString: @"n"]) changed[key] = @"0.01";
		else if ([key isEqualToString: @"t"]) changed[key] = [NSNull null];
		else if ([key isEqualToString: @"b"]) changed[key] = @YES;
		else changed[key] = @"2026-02-28T18:29:58Z";
		MADPublicationParameterIdentity *other = MADPublicationParameterIdentityForDeclarations(
			statement.parameters, changed, directory, NO, YES, &error);
		XCTAssertNotNil(other, @"%@", error);
		XCTAssertNotEqualObjects(first.valueFingerprint[@"digest"], other.valueFingerprint[@"digest"], @"%@", key);
	}

	// Missing verified key fails closed and never echoes a value.
	NSString *keyPath = [directory.path stringByAppendingPathComponent: @".publication-param.key"];
	NSString *movedPath = [directory.path stringByAppendingPathComponent: @"key.moved"];
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtPath: keyPath toPath: movedPath error: NULL]);
	NSMutableDictionary *secret = [[self baseValues] mutableCopy];
	secret[@"t"] = @"do-not-echo-this-value";
	NSError *missingKeyError = nil;
	MADPublicationParameterIdentity *missing = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, secret, directory, NO, YES, &missingKeyError);
	XCTAssertNil(missing);
	XCTAssertNotNil(missingKeyError);
	XCTAssertFalse([missingKeyError.localizedDescription containsString: @"do-not-echo-this-value"]);
	[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
}

- (void)testDeclarationDigestDependsOnOrderAndTypes {
	NSString *firstText = @"PARAMETER a INTEGER;\nPARAMETER b TEXT NULL;\nSELECT :a AS a FROM alpha.Orders AS o;";
	NSString *secondText = @"PARAMETER b TEXT NULL;\nPARAMETER a INTEGER;\nSELECT :a AS a FROM alpha.Orders AS o;";
	MADQLStatement *first = MADQLParseStatement(firstText).statement;
	MADQLStatement *second = MADQLParseStatement(secondText).statement;
	XCTAssertNotNil(first);
	XCTAssertNotNil(second);
	XCTAssertNotEqualObjects(MADPublicationParameterDeclarationDigest(first.parameters),
							 MADPublicationParameterDeclarationDigest(second.parameters));
	XCTAssertEqualObjects(MADPublicationParameterDeclarationDigest(first.parameters),
						  MADPublicationParameterDeclarationDigest(first.parameters));
}

- (void)testDurablePinProtectsPruneAndDeadMarkerIsReclaimed {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pin-test-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSString *generation = NSUUID.UUID.UUIDString;
	NSString *rowName = [generation stringByAppendingPathExtension: @"maddb"];
	NSString *mapName = [generation stringByAppendingPathExtension: @"mdcache"];
	NSString *rowPath = [directory.path stringByAppendingPathComponent: rowName];
	NSString *mapPath = [directory.path stringByAppendingPathComponent: mapName];
	XCTAssertTrue([fileManager createFileAtPath: rowPath contents: [NSData data] attributes: nil]);
	XCTAssertTrue([fileManager createFileAtPath: mapPath contents: [NSData data] attributes: nil]);
	NSError *error = nil;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: generation
											  inCacheDirectory: directory
												 alreadyLocked: NO
														 error: &error];
	XCTAssertNotNil(pin, @"%@", error);
	XCTAssertTrue([fileManager fileExistsAtPath: pin.markerPath]);
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	XCTAssertTrue([fileManager fileExistsAtPath: rowPath], @"a live pin protects its generation");
	[pin releasePin];
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	XCTAssertFalse([fileManager fileExistsAtPath: rowPath], @"releasing the pin allows prune");
	XCTAssertFalse([fileManager fileExistsAtPath: mapPath]);

	// A legacy PID-only marker for a dead process is reclaimed.
	NSString *deadGeneration = NSUUID.UUID.UUIDString;
	NSString *deadRow = [directory.path stringByAppendingPathComponent:
		[deadGeneration stringByAppendingPathExtension: @"maddb"]];
	XCTAssertTrue([fileManager createFileAtPath: deadRow contents: [NSData data] attributes: nil]);
	NSString *deadMarker = [directory.path stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-serve-pin-%@-999999", deadGeneration]];
	XCTAssertTrue([fileManager createFileAtPath: deadMarker contents: [NSData data] attributes: nil]);
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	XCTAssertFalse([fileManager fileExistsAtPath: deadMarker]);
	XCTAssertFalse([fileManager fileExistsAtPath: deadRow]);

	// The lock file is advisory and never unlinked.
	XCTAssertTrue(MADPublicationWithLock(directory, 0, &error, ^BOOL(NSError **lockError) { (void)lockError; return YES; }));
	XCTAssertTrue([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent: @".publication.lock"]]);
	[fileManager removeItemAtURL: directory error: NULL];
}

- (void)testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pending-map-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSURL *stableMapURL = [directory URLByAppendingPathComponent: @"stable.mdcache"];
	XCTAssertTrue([fileManager createFileAtPath: stableMapURL.path contents: [NSData data] attributes: nil]);
	MADPITestCacheDocument *document = [[MADPITestCacheDocument alloc] initWithFileURL:
		[directory URLByAppendingPathComponent: @"fixture.mad"]];
	document.testCacheURL = stableMapURL;

	// Only the stable map: no retained modern generation.
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGeneration(document));
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, nil));

	NSString *ownMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent: ownMap]
									   contents: [NSData data] attributes: nil]);
	// Without naming it, a UUID map looks like a foreign retained modern generation.
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGeneration(document));
	// Naming the transaction's exact own leaf ignores only it.
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]));
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: @"different.mdcache"]));
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObject: [@"prefix" stringByAppendingString: ownMap]]));

	// A concurrent/foreign generation map is never ignored, even when it is an
	// empty or incomplete file: the scan is about ownership, not readability.
	NSString *foreignMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent: foreignMap]
									   contents: [NSData data] attributes: nil]);
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]));
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObjects: ownMap, foreignMap, nil]));
	// Removing the own map leaves the foreign one counted with no ignore set.
	XCTAssertTrue([fileManager removeItemAtPath: [directory.path stringByAppendingPathComponent: ownMap] error: NULL]);
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGeneration(document));
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
				  @"ignoring a missing own map does not hide a foreign generation");
	[fileManager removeItemAtURL: directory error: NULL];
}

@end
