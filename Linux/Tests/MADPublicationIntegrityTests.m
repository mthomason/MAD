//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublicationIntegrityTests.m
//  Linux/Tests (ported identically to Windows/Engine/Tests)
//
//  Focused coverage for the shared publication lock/pin contract and the
//  parameter declaration/value identity used by version-2 generation receipts.
//

#import "MADTestSupport.h"
#import <MAD/MADPublication.h>
#if defined(_WIN32)
#include <windows.h>
#include <stdlib.h>
#endif
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLDocumentPersistence.h>

static MADQLStatement *MADPITestParameterStatement(void) {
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
	MAD_PASS(parsed.succeeded, "parameter declaration program parses: %s", [[parsed.diagnostics description] UTF8String]);
	return parsed.statement;
}

static NSDictionary<NSString *, id> *MADPITestBaseValues(void) {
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

static void testParameterIdentityCanonicalizationAndDistinctions(void) {
	MADQLStatement *statement = MADPITestParameterStatement();
	MAD_PASS(statement != nil, "parameter statement exists");
	if (statement == nil) return;
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-param-identity-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath];
	MAD_PASS([[NSFileManager defaultManager] createDirectoryAtURL: directory
									  withIntermediateDirectories: YES attributes: nil error: NULL],
			 "parameter identity temp directory created");
	NSError *error = nil;
	NSDictionary *normalized = nil;
	BOOL ok = MADPublicationNormalizeParameterValues(statement.parameters, MADPITestBaseValues(), YES, &normalized, &error);
	MAD_PASS(ok, "base parameter values normalize: %s", [[error description] UTF8String]);
	if (ok) {
		MAD_PASS_EQUAL(normalized[@"n"], @"0.00", "decimal value preserves declared scale");
		MAD_PASS_EQUAL(normalized[@"tm"], @"23:59:59.12", "time canonicalizes trailing fractional zeros");
		MAD_PASS_EQUAL(normalized[@"ts"], @"2026-02-28T23:59:59", "timestamp canonicalizes");
		MAD_PASS_EQUAL(normalized[@"tz"], @"2026-02-28T18:29:59Z", "timestamptz normalizes to UTC");
	}
	MADPublicationParameterIdentity *first = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, normalized, directory, YES, YES, &error);
	MAD_PASS(first != nil, "first keyed identity computes: %s", [[error description] UTF8String]);
	if (first == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
		return;
	}
	MAD_PASS(first.parameterized, "parameterized identity flagged");
	MAD_PASS_EQUAL(first.valueFingerprint[@"scheme"], @"MAD-PARAM-VALUES-V1", "fingerprint scheme");
	MAD_PASS_EQUAL(first.valueFingerprint[@"algorithm"], @"hmac-sha256", "fingerprint algorithm");
	MAD_PASS([first.valueFingerprint allKeys].count == 4, "fingerprint has exactly four members");
#if !defined(_WIN32)
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:
		[directory.path stringByAppendingPathComponent: @".publication-param.key"] error: NULL];
	MAD_PASS(([attributes[NSFilePosixPermissions] unsignedShortValue] & 077) == 0,
			 "parameter key is owner-only");
#endif

	NSMutableDictionary *equivalent = [MADPITestBaseValues() mutableCopy];
	equivalent[@"n"] = @"000.00";
	equivalent[@"tm"] = @"23:59:59.12";
	equivalent[@"ts"] = @"2026-02-28T23:59:59";
	equivalent[@"tz"] = @"2026-02-28T18:29:59Z";
	NSDictionary *equivalentNormalized = nil;
	ok = MADPublicationNormalizeParameterValues(statement.parameters, equivalent, YES, &equivalentNormalized, &error);
	MAD_PASS(ok, "equivalent parameter spellings normalize: %s", [[error description] UTF8String]);
	MADPublicationParameterIdentity *same = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, equivalentNormalized, directory, NO, YES, &error);
	MAD_PASS(same != nil, "equivalent identity computes");
	if (same != nil) {
		MAD_PASS_EQUAL(first.valueFingerprint[@"digest"], same.valueFingerprint[@"digest"],
					   "equivalent spellings produce the same keyed digest");
		MAD_PASS_EQUAL(first.declarationDigest, same.declarationDigest, "declaration digest matches");
	}
	[equivalent release];

	for (NSString *key in @[@"i", @"n", @"t", @"b", @"tz"]) {
		NSMutableDictionary *changed = [MADPITestBaseValues() mutableCopy];
		if ([key isEqualToString: @"i"]) changed[key] = @1;
		else if ([key isEqualToString: @"n"]) changed[key] = @"0.01";
		else if ([key isEqualToString: @"t"]) changed[key] = [NSNull null];
		else if ([key isEqualToString: @"b"]) changed[key] = @YES;
		else changed[key] = @"2026-02-28T18:29:58Z";
		MADPublicationParameterIdentity *other = MADPublicationParameterIdentityForDeclarations(
			statement.parameters, changed, directory, NO, YES, &error);
		MAD_PASS(other != nil, "changed identity computes");
		if (other != nil) {
			MAD_PASS(![first.valueFingerprint[@"digest"] isEqual: other.valueFingerprint[@"digest"]],
					 "parameter distinction '%s' changes the keyed digest", [key UTF8String]);
		}
		[changed release];
	}

	NSString *keyPath = [directory.path stringByAppendingPathComponent: @".publication-param.key"];
	NSString *movedPath = [directory.path stringByAppendingPathComponent: @"key.moved"];
	MAD_PASS([[NSFileManager defaultManager] moveItemAtPath: keyPath toPath: movedPath error: NULL],
			 "parameter key can be moved aside");
	NSMutableDictionary *secret = [MADPITestBaseValues() mutableCopy];
	secret[@"t"] = @"do-not-echo-this-value";
	NSError *missingKeyError = nil;
	MADPublicationParameterIdentity *missing = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, secret, directory, NO, YES, &missingKeyError);
	MAD_PASS(missing == nil, "missing parameter key fails closed");
	MAD_PASS(missingKeyError != nil, "missing key reports an error");
	if (missingKeyError != nil) {
		MAD_PASS(![missingKeyError.localizedDescription containsString: @"do-not-echo-this-value"],
				 "missing-key error does not echo the secret parameter value");
	}
	[secret release];
	[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
}

static void testDeclarationDigestDependsOnOrderAndTypes(void) {
	NSString *firstText = @"PARAMETER a INTEGER;\nPARAMETER b TEXT NULL;\nSELECT :a AS a FROM alpha.Orders AS o;";
	NSString *secondText = @"PARAMETER b TEXT NULL;\nPARAMETER a INTEGER;\nSELECT :a AS a FROM alpha.Orders AS o;";
	MADQLStatement *first = MADQLParseStatement(firstText).statement;
	MADQLStatement *second = MADQLParseStatement(secondText).statement;
	MAD_PASS(first != nil && second != nil, "both parameter statements parse");
	if (first == nil || second == nil) return;
	NSString *firstDigest = MADPublicationParameterDeclarationDigest(first.parameters);
	MAD_PASS(![firstDigest isEqual: MADPublicationParameterDeclarationDigest(second.parameters)],
			 "declaration digest depends on declaration order");
	MAD_PASS_EQUAL(firstDigest, MADPublicationParameterDeclarationDigest(first.parameters),
				   "declaration digest is deterministic");
}


@interface MADPITestCacheDocument : MADHeadlessDocument
@property (nonatomic, copy) NSURL *testCacheURL;
@end

@implementation MADPITestCacheDocument
@synthesize testCacheURL = _testCacheURL;
- (NSURL *)urlDataTableCache {
	return _testCacheURL;
}
@end

static void testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pending-map-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 "pending-map temp directory created");
	NSURL *stableMapURL = [directory URLByAppendingPathComponent: @"stable.mdcache"];
	MAD_PASS([fileManager createFileAtPath: stableMapURL.path contents: [NSData data] attributes: nil], "stable map created");
	MADPITestCacheDocument *document = [[MADPITestCacheDocument alloc] initWithFileURL:
		[directory URLByAppendingPathComponent: @"fixture.mad"]];
	document.testCacheURL = stableMapURL;

	MAD_PASS(!MADPublicationCacheHasRetainedModernGeneration(document), "only the stable map is not a retained modern generation");
	MAD_PASS(!MADPublicationCacheHasRetainedModernGenerationIgnoring(document, nil), "nil ignore set matches the plain scan");

	NSString *ownMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	MAD_PASS([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: ownMap]
								  contents: [NSData data] attributes: nil], "own pending map created");
	MAD_PASS(MADPublicationCacheHasRetainedModernGeneration(document), "a UUID map counts as foreign without an ignore set");
	MAD_PASS(!MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
			 "the exact own pending map is ignored");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: @"different.mdcache"]),
			 "a different ignored name does not hide the own map");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObject: [@"prefix" stringByAppendingString: ownMap]]),
			 "a prefix of the own name does not ignore it");

	NSString *foreignMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	MAD_PASS([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: foreignMap]
								  contents: [NSData data] attributes: nil], "foreign generation map created");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
			 "a concurrent foreign generation still counts while only the own map is ignored");
	MAD_PASS(!MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObjects: ownMap, foreignMap, nil]),
			 "passing both exact names leaves only the stable map");
	MAD_PASS([fileManager removeItemAtPath: [directoryPath stringByAppendingPathComponent: ownMap] error: NULL],
			 "own pending map removed");
	MAD_PASS(MADPublicationCacheHasRetainedModernGeneration(document),
			 "the foreign generation remains retained");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
			 "ignoring an absent own map does not hide a foreign generation");
	[document release];
	[fileManager removeItemAtURL: directory error: NULL];
}

static void testDurablePinProtectsPruneAndDeadMarkerIsReclaimed(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pin-test-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 "pin temp directory created");
	NSString *generation = NSUUID.UUID.UUIDString;
	NSString *rowName = [generation stringByAppendingPathExtension: @"maddb"];
	NSString *mapName = [generation stringByAppendingPathExtension: @"mdcache"];
	NSString *rowPath = [directory.path stringByAppendingPathComponent: rowName];
	NSString *mapPath = [directory.path stringByAppendingPathComponent: mapName];
	MAD_PASS([fileManager createFileAtPath: rowPath contents: [NSData data] attributes: nil], "row file created");
	MAD_PASS([fileManager createFileAtPath: mapPath contents: [NSData data] attributes: nil], "map file created");
	NSError *error = nil;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: generation
											  inCacheDirectory: directory
												 alreadyLocked: NO
														 error: &error];
	MAD_PASS(pin != nil, "durable pin acquired: %s", [[error description] UTF8String]);
	if (pin != nil) {
		MAD_PASS([fileManager fileExistsAtPath: pin.markerPath], "pin marker exists");
		MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
		MAD_PASS([fileManager fileExistsAtPath: rowPath], "a live pin protects its generation");
		[pin releasePin];
		MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
		MAD_PASS(![fileManager fileExistsAtPath: rowPath], "releasing the pin allows prune");
		MAD_PASS(![fileManager fileExistsAtPath: mapPath], "prune removes the retained map");
	}

	NSString *deadGeneration = NSUUID.UUID.UUIDString;
	NSString *deadRow = [directory.path stringByAppendingPathComponent:
		[deadGeneration stringByAppendingPathExtension: @"maddb"]];
	MAD_PASS([fileManager createFileAtPath: deadRow contents: [NSData data] attributes: nil], "dead row file created");
	NSString *deadMarker = [directory.path stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-serve-pin-%@-999999", deadGeneration]];
	MAD_PASS([fileManager createFileAtPath: deadMarker contents: [NSData data] attributes: nil], "dead pin marker created");
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	MAD_PASS(![fileManager fileExistsAtPath: deadMarker], "dead PID-only marker is reclaimed");
	MAD_PASS(![fileManager fileExistsAtPath: deadRow], "dead marker's generation is pruned");

	MAD_PASS(MADPublicationWithLock(directory, 0, &error, ^BOOL(NSError **lockError) { (void)lockError; return YES; }),
			 "shared lock acquires");
	MAD_PASS([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent: @".publication.lock"]],
			 "lock file is present");
	[fileManager removeItemAtURL: directory error: NULL];
}

static void testWindowsOpenHandleLeavesRowForNextPrune(void) {
#if defined(_WIN32)
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-win-handle-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 "Windows handle temp directory created");
	NSString *generation = NSUUID.UUID.UUIDString;
	NSString *rowPath = [directory.path stringByAppendingPathComponent:
		[generation stringByAppendingPathExtension: @"maddb"]];
	NSString *mapPath = [directory.path stringByAppendingPathComponent:
		[generation stringByAppendingPathExtension: @"mdcache"]];
	MAD_PASS([fileManager createFileAtPath: rowPath contents: [NSData data] attributes: nil], "row file created");
	MAD_PASS([fileManager createFileAtPath: mapPath contents: [NSData data] attributes: nil], "map file created");
	const char *utf8 = rowPath.UTF8String;
	int wideLength = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	HANDLE handle = INVALID_HANDLE_VALUE;
	if (wideLength > 0) {
		wchar_t *wide = malloc((size_t)wideLength * sizeof(wchar_t));
		if (wide != NULL && MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, wideLength) > 0) {
			handle = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL,
								 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
		}
		free(wide);
	}
	MAD_PASS(handle != INVALID_HANDLE_VALUE, "row file opened without delete sharing");
	if (handle != INVALID_HANDLE_VALUE) {
		MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
		MAD_PASS([fileManager fileExistsAtPath: rowPath],
				 "an open Windows handle keeps its row file for a later prune");
		CloseHandle(handle);
	}
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	MAD_PASS(![fileManager fileExistsAtPath: rowPath], "closing the handle lets the next prune remove the row");
	MAD_PASS(![fileManager fileExistsAtPath: mapPath], "the unreferenced map is removed");
	[fileManager removeItemAtURL: directory error: NULL];
#else
	return;
#endif
}

MAD_TEST_MAIN("MADPublicationIntegrityTests",
			  MAD_TEST(testParameterIdentityCanonicalizationAndDistinctions),
			  MAD_TEST(testDeclarationDigestDependsOnOrderAndTypes),
			  MAD_TEST(testDurablePinProtectsPruneAndDeadMarkerIsReclaimed),
			  MAD_TEST(testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount),
			  MAD_TEST(testWindowsOpenHandleLeavesRowForNextPrune));
