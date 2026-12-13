//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRecoveryStoreTests.m
//  Linux/Tests
//
//  The shared recovery contract: a session identity and owner lease, complete
//  validated checkpoints, bounded retention, exclusive claim, discard, and a
//  listing that offers abandoned work without touching a live session.  The
//  checkpoint fixture is a real portable archive; the store reopens it before
//  publishing, so these tests exercise that validation too.
//

#import "MADTestSupport.h"

#import <MAD/MADDocumentRecoveryStore.h>

#include <sys/types.h>
#include <unistd.h>

static NSString *MADRecoveryRepositoryRoot(void) {
	NSString *testFile = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *linuxDirectory = [testFile stringByDeletingLastPathComponent];
	return [linuxDirectory stringByDeletingLastPathComponent];
}

static NSString *MADRecoveryFixturePath(void) {
	return [[MADRecoveryRepositoryRoot() stringByAppendingPathComponent: @"CLI/Fixtures"]
			stringByAppendingPathComponent: @"London.portable.mad"];
}

static NSData *MADRecoveryFixtureBytes(void) {
	return [NSData dataWithContentsOfFile: MADRecoveryFixturePath()];
}

static NSString *MADRecoveryTestHostName(void) {
	char buffer[256] = {0};
	if (gethostname(buffer, sizeof(buffer) - 1) != 0) return @"";
	return [NSString stringWithUTF8String: buffer] ?: @"";
}

static BOOL MADRecoveryWriteLease(NSURL *sessionDirectory, NSNumber *pid, NSString *updatedAt) {
	NSDictionary *lease = @{ @"version": @1,
							 @"pid": pid,
							 @"host": MADRecoveryTestHostName(),
							 @"updatedAt": updatedAt ?: @"2020-01-01T00:00:00Z" };
	NSData *data = [NSJSONSerialization dataWithJSONObject: lease options: 0 error: NULL];
	return data != nil && [data writeToURL: [sessionDirectory URLByAppendingPathComponent: @"owner.json"]
								atomically: YES];
}

@interface MADRecoveryTestDocument : NSObject <MADRecoveryWritableDocument>
@property (nonatomic, retain) NSData *bytes;
@property (nonatomic) BOOL validationSucceeds;
@end

@implementation MADRecoveryTestDocument
- (instancetype)init {
	if (self = [super init]) _validationSucceeds = YES;
	return self;
}
- (BOOL)writeCheckpointToURL:(NSURL *)url error:(NSError *__autoreleasing *)__unused error {
	return [self.bytes writeToURL: url atomically: NO];
}
- (BOOL)validateCheckpointAtURL:(NSURL *)__unused url error:(NSError *__autoreleasing *)error {
	if (self.validationSucceeds) return YES;
	if (error != NULL) {
		*error = [NSError errorWithDomain: @"MADRecoveryTest" code: 1 userInfo: @{
			NSLocalizedDescriptionKey: @"injected checkpoint validation failure" }];
	}
	return NO;
}
- (void)dealloc {
	[_bytes release];
	[super dealloc];
}
@end

static NSURL *MADRecoveryTestDirectory(void) {
	return [[NSURL fileURLWithPath: NSTemporaryDirectory()]
			URLByAppendingPathComponent: [NSString stringWithFormat: @"mad-recovery-%@", [[NSUUID UUID] UUIDString]]
							isDirectory: YES];
}

static void MADRecoveryTestRemove(NSURL *directory) {
	[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
}

static void testCheckpointRetentionAndListing(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Untitled Draft" baseDigest: nil error: NULL];
	MAD_PASS(session != nil, "an untitled session starts");

	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 1 dirty: YES error: NULL],
			 "the first checkpoint is written");
	MAD_PASS([store checkpointDocument: document session: session revision: 2 dirty: YES error: NULL],
			 "the second checkpoint is written");
	MAD_PASS([store checkpointDocument: document session: session revision: 3 dirty: YES error: NULL],
			 "the third checkpoint is written");

	NSArray<MADRecoverySession *> *sessions = [store sessionsWithError: NULL];
	MAD_PASS(sessions.count == 1, "one checkpointed session is listed");
	MADRecoverySession *listed = sessions.firstObject;
	MAD_PASS(listed.revision == 3, "the listing reports the newest revision");
	MAD_PASS(listed.byteCount == archive.length, "the listing reports the newest checkpoint size");
	MAD_PASS(listed.checkpointURL != nil, "the listing names a readable checkpoint");
	MAD_PASS(listed.live, "a session owned by this process is live");

	NSURL *sessionDirectory = [directory URLByAppendingPathComponent: session.sessionID isDirectory: YES];
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: sessionDirectory.path error: NULL];
	NSUInteger checkpoints = 0;
	for (NSString *name in names) {
		if ([name hasPrefix: @"checkpoint-"] && [name.pathExtension isEqualToString: @"mad"]) checkpoints++;
	}
	MAD_PASS(checkpoints == 2, "retention keeps the latest two checkpoints");
	if (checkpoints != 2) {
		fprintf(stderr, "        checkpoints=%lu names=%s\n", (unsigned long)checkpoints,
				[[names description] UTF8String]);
	}

	MAD_PASS([store discardSession: listed error: NULL], "the session is discarded");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: listed.checkpointURL.URLByDeletingLastPathComponent.path],
			 "discard removes the session directory");
	MADRecoveryTestRemove(directory);
}

static void testOnlyCompleteCheckpointsAreOffered(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"No checkpoint" baseDigest: nil error: NULL];
	MAD_PASS(session != nil, "a session starts before its first checkpoint");
	[store touchSession: session error: NULL];
	MAD_PASS([store sessionsWithError: NULL].count == 0,
			 "a session without a checkpoint is not offered for recovery");
	MAD_PASS([store discardSession: session error: NULL], "the empty session is discarded");
	MADRecoveryTestRemove(directory);
}

static void testSourceIdentityAndDigestRoundTrip(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	NSURL *source = [NSURL fileURLWithPath: @"/tmp/source.mad"];
	MADRecoverySession *session = [store beginSessionForDocumentURL: source
															   name: @"Source"
														 baseDigest: @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
															  error: NULL];
	MAD_PASS(session != nil, "a saved-document session starts");
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 7 dirty: YES error: NULL],
			 "a checkpoint is written");

	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed != nil, "the checkpointed session is listed");
	MAD_PASS([listed.sourceURL.path isEqualToString: source.path], "the source path round trips");
	MAD_PASS([listed.baseDigest isEqualToString: @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"],
			 "the base digest round trips");
	MAD_PASS(listed.revision == 7, "the revision round trips");
	MAD_PASS(listed.dirty, "a checkpoint is always offered as unsaved work");
	MAD_PASS([store discardSession: listed error: NULL], "the session is discarded");
	MADRecoveryTestRemove(directory);
}

static void testLiveOwnerSurvivesAnAgedLease(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Idle" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 1 dirty: YES error: NULL],
			 "the idle editor's checkpoint is written");

	NSURL *sessionDirectory = [directory URLByAppendingPathComponent: session.sessionID isDirectory: YES];
	MAD_PASS(MADRecoveryWriteLease(sessionDirectory, @(getpid()), @"2020-01-01T00:00:00Z"),
			 "the owner's lease is made ten minutes old");
	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed.live, "a live process stays the owner regardless of lease age");

	MAD_PASS(MADRecoveryWriteLease(sessionDirectory, @(getppid()), @"2020-01-01T00:00:00Z"),
			 "another live process is recorded as the owner");
	MADRecoverySession *foreign = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(foreign.live, "a live foreign process is live even with an aged lease");
	NSError *claimError = nil;
	MAD_PASS([store claimSessionWithIdentifier: session.sessionID error: &claimError] == nil && claimError != nil,
			 "claiming a live foreign session is refused");
	NSError *discardError = nil;
	MAD_PASS(![store discardSession: foreign error: &discardError] && discardError != nil,
			 "discarding a live foreign session is refused");
	MAD_PASS(MADRecoveryWriteLease(sessionDirectory, @(getpid()), @"2020-01-01T00:00:00Z"),
			 "the lease returns to this process");
	MAD_PASS([store discardSession: [store sessionsWithError: NULL].firstObject error: NULL],
			 "the session is discarded by its owner");
	MADRecoveryTestRemove(directory);
}

static void testDeadOwnerIsAbandonedAndClaimable(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Crashed" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 4 dirty: YES error: NULL],
			 "the crashed editor's checkpoint is written");
	NSURL *sessionDirectory = [directory URLByAppendingPathComponent: session.sessionID isDirectory: YES];
	MAD_PASS(MADRecoveryWriteLease(sessionDirectory, @2147483647, @"2020-01-01T00:00:00Z"),
			 "the dead process's lease is recorded");
	MADRecoverySession *abandoned = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(!abandoned.live, "a dead process's session is abandoned");

	NSError *error = nil;
	MADRecoverySession *claimed = [store claimSessionWithIdentifier: session.sessionID error: &error];
	MAD_PASS(claimed != nil && claimed.live, "the abandoned session is claimed exclusively");
	MAD_PASS([store claimSessionWithIdentifier: session.sessionID error: &error] != nil,
			 "the owner may claim its session again");
	MAD_PASS([store discardSession: claimed error: NULL], "the claimed session is discarded");
	MADRecoveryTestRemove(directory);
}

static void testMetadataLossAndCorruptionFallBackToTheNewestValidRevision(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Damaged" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 1 dirty: YES error: NULL],
			 "the first valid checkpoint is written");
	MAD_PASS([store checkpointDocument: document session: session revision: 2 dirty: YES error: NULL],
			 "the second valid checkpoint is written");
	NSURL *sessionDirectory = [directory URLByAppendingPathComponent: session.sessionID isDirectory: YES];
	NSURL *newest = [sessionDirectory URLByAppendingPathComponent: @"checkpoint-2.mad"];
	NSData *garbage = [@"not a mad archive" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([garbage writeToURL: newest atomically: YES], "the newest checkpoint is corrupted");

	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed != nil, "the session is still offered");
	MAD_PASS(listed.revision == 1, "the newest valid revision is offered");
	MAD_PASS([listed.checkpointURL.lastPathComponent isEqualToString: @"checkpoint-1.mad"],
			 "the corrupt newest checkpoint is not offered");

	MAD_PASS([[NSFileManager defaultManager] removeItemAtURL: [sessionDirectory URLByAppendingPathComponent: @"session.json"]
													  error: NULL],
			 "the session metadata is removed");
	MADRecoverySession *reconstructed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(reconstructed != nil && [reconstructed.sessionID isEqualToString: session.sessionID],
			 "a session is reconstructed from a valid checkpoint without metadata");
	MAD_PASS(reconstructed.revision == 1 && reconstructed.checkpointURL != nil,
			 "the reconstructed session names the newest valid checkpoint");

	MAD_PASS([garbage writeToURL: [sessionDirectory URLByAppendingPathComponent: @"checkpoint-1.mad"] atomically: YES],
			 "the last valid checkpoint is corrupted");
	MAD_PASS([store sessionsWithError: NULL].count == 0,
			 "a session with no valid checkpoint is not offered");
	MADRecoveryTestRemove(directory);
}

static void testFailedValidationKeepsThePriorCheckpoint(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Validation" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 1 dirty: YES error: NULL],
			 "the prior valid checkpoint is written");
	document.validationSucceeds = NO;
	NSError *error = nil;
	MAD_PASS(![store checkpointDocument: document session: session revision: 2 dirty: YES error: &error],
			 "a checkpoint that fails reopen validation is refused");
	MAD_PASS(error != nil, "the validation failure carries an error");
	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed.revision == 1, "the prior valid checkpoint survives a failed replacement");
	MAD_PASS([store discardSession: listed error: NULL], "the session is discarded");
	MADRecoveryTestRemove(directory);
}

static void testMetadataCannotEscapeTheStore(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	NSURL *sessionDirectory = [directory URLByAppendingPathComponent: @"not-a-session" isDirectory: YES];
	[[NSFileManager defaultManager] createDirectoryAtURL: sessionDirectory
							 withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *metadata = [@"{\"version\":1,\"sessionId\":\"../../outside\",\"name\":\"escape\"}"
						dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([metadata writeToURL: [sessionDirectory URLByAppendingPathComponent: @"session.json"] atomically: NO],
			 "the malformed session metadata is written");
	MAD_PASS([store sessionsWithError: NULL].count == 0,
			 "metadata whose session id is not its directory is ignored");
	MADRecoveryTestRemove(directory);
}

static void testInvalidSessionIsRefused(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = MADRecoveryFixtureBytes();
	NSError *error = nil;
	MAD_PASS(![store checkpointDocument: document session: nil revision: 1 dirty: YES error: &error],
			 "a checkpoint without a session is refused");
	MAD_PASS(error != nil, "the refusal carries an error");
	MAD_PASS([store claimSessionWithIdentifier: @"not-a-uuid" error: &error] == nil && error != nil,
			 "a malformed claim is refused");
	MADRecoveryTestRemove(directory);
}

MAD_TEST_MAIN("MADDocumentRecoveryStoreTests",
	MAD_TEST(testCheckpointRetentionAndListing),
	MAD_TEST(testOnlyCompleteCheckpointsAreOffered),
	MAD_TEST(testSourceIdentityAndDigestRoundTrip),
	MAD_TEST(testLiveOwnerSurvivesAnAgedLease),
	MAD_TEST(testDeadOwnerIsAbandonedAndClaimable),
	MAD_TEST(testMetadataLossAndCorruptionFallBackToTheNewestValidRevision),
	MAD_TEST(testFailedValidationKeepsThePriorCheckpoint),
	MAD_TEST(testMetadataCannotEscapeTheStore),
	MAD_TEST(testInvalidSessionIsRefused));
