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
@property (nonatomic) BOOL writeSucceeds;
@end

@implementation MADRecoveryTestDocument
- (instancetype)init {
	if (self = [super init]) {
		_validationSucceeds = YES;
		_writeSucceeds = YES;
	}
	return self;
}
- (BOOL)writeCheckpointToURL:(NSURL *)url error:(NSError *__autoreleasing *)error {
	if (!self.writeSucceeds) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADRecoveryTest" code: 2 userInfo: @{
				NSLocalizedDescriptionKey: @"injected checkpoint write failure" }];
		}
		return NO;
	}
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

@interface MADRecoveryFailingStore : MADDocumentRecoveryStore
@end

@implementation MADRecoveryFailingStore
- (MADRecoverySession *)beginSessionForDocumentURL:(NSURL *)__unused sourceURL
											  name:(NSString *)__unused name
										baseDigest:(NSString *)__unused baseDigest
											 error:(NSError *__autoreleasing *)error {
	if (error != NULL) {
		*error = [NSError errorWithDomain: @"MADRecoveryTest" code: 3 userInfo: @{
			NSLocalizedDescriptionKey: @"injected seeded-session failure" }];
	}
	return nil;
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

	MAD_PASS([store discardSession: session error: NULL], "the session is discarded");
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
	MAD_PASS([store discardSession: session error: NULL], "the session is discarded");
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
	MAD_PASS([store discardSession: session error: NULL],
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
	MAD_PASS(claimed.ownerToken.length > 0, "the claim carries a handle token");
	MAD_PASS([store claimSessionWithIdentifier: session.sessionID
									ownerToken: claimed.ownerToken
										 error: &error] != nil,
			 "the same handle may claim its session again");
	NSError *otherError = nil;
	MAD_PASS([store claimSessionWithIdentifier: session.sessionID
									ownerToken: [[NSUUID UUID] UUIDString]
										 error: &otherError] == nil && otherError != nil,
			 "a second handle in this process cannot claim the live session");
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

	// A new checkpoint prunes the corrupt newest file, never the valid edit
	// before it: the fallback remains and the new edit becomes the offer.
	MAD_PASS([store checkpointDocument: document session: session revision: 3 dirty: YES error: NULL],
			 "a checkpoint after corruption is written");
	MADRecoverySession *afterPrune = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(afterPrune.revision == 3 && afterPrune.sequence == 3,
			 "pruning keeps the last valid checkpoint and the new edit");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:
			   [sessionDirectory URLByAppendingPathComponent: @"checkpoint-2.mad"].path],
			 "pruning removes the corrupt checkpoint once a valid one is retained");

	MAD_PASS([garbage writeToURL: [sessionDirectory URLByAppendingPathComponent: @"checkpoint-1.mad"] atomically: YES],
			 "the earlier valid checkpoint is corrupted");
	MAD_PASS([garbage writeToURL: [sessionDirectory URLByAppendingPathComponent: @"checkpoint-3.mad"] atomically: YES],
			 "the newest valid checkpoint is corrupted");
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
	MAD_PASS([store discardSession: session error: NULL], "the session is discarded");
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


static BOOL MADRecoveryWriteSessionMetadata(NSURL *sessionDirectory, NSString *sessionID,
											NSString *name, NSInteger revision,
											NSString *recoveredFrom) {
	NSMutableDictionary *metadata = [@{
		@"version": @1,
		@"sessionId": sessionID,
		@"name": name ?: @"Untitled",
		@"revision": @(revision),
		@"dirty": @YES,
		@"updatedAt": @"2020-01-01T00:00:00Z",
		@"byteCount": @0,
		@"untitled": @YES,
	} mutableCopy];
	if (recoveredFrom.length > 0) metadata[@"recoveredFrom"] = recoveredFrom;
	NSData *data = [NSJSONSerialization dataWithJSONObject: metadata options: 0 error: NULL];
	return data != nil && [data writeToURL: [sessionDirectory URLByAppendingPathComponent: @"session.json"]
								atomically: YES];
}

/// A second crash must not reuse the first process's change counter as durable
/// ordering.  The recovered working session starts at sequence 1 even though
/// its revision (100) is below the predecessor's file names; the next edit gets
/// sequence 2, and a second recovery continues to offer the newest edit.
static void testSecondCrashPreservesTheNewerEdit(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADRecoveryTestDirectory();
	[manager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *source = [directory URLByAppendingPathComponent: @"Second Crash Source.mad"];
	MAD_PASS([archive writeToURL: source atomically: YES], "the source document is written");
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: source
															   name: @"Second Crash"
														 baseDigest: @"fixture-digest"
															  error: NULL];
	MAD_PASS(session != nil, "the first editor begins a session");
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	NSURL *oldDirectory = [directory URLByAppendingPathComponent: session.sessionID isDirectory: YES];
	// The pre-Stage-2.2 store named checkpoints by the process-local revision.
	// Recreate that layout: recovery must not pick sequence 1/2 as if they were
	// revisions 1/2, and the recovered editor's later revisions start low again.
	MAD_PASS([archive writeToURL: [oldDirectory URLByAppendingPathComponent: @"checkpoint-99.mad"]
					  atomically: YES], "the first legacy old checkpoint is written");
	MAD_PASS([archive writeToURL: [oldDirectory URLByAppendingPathComponent: @"checkpoint-100.mad"]
					  atomically: YES], "the second legacy old checkpoint is written");
	MAD_PASS(MADRecoveryWriteSessionMetadata(oldDirectory, session.sessionID, @"Second Crash", 100, nil),
			 "the legacy metadata records revision 100");
	MAD_PASS(MADRecoveryWriteLease(oldDirectory, @2147483647, @"2020-01-01T00:00:00Z"),
			 "the first editor is killed");

	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed.revision == 100 && listed.sequence == 100,
			 "the old session is offered at revision 100, sequence 100");
	NSError *error = nil;
	MADRecoverySession *working = [store beginRecoveredSessionFromSession: listed
																	 name: @"Second Crash"
																	error: &error];
	MAD_PASS(working != nil, "the killed editor's checkpoint seeds a working session");
	if (working == nil) {
		MADRecoveryTestRemove(directory);
		return;
	}
	MAD_PASS(![working.sessionID isEqualToString: session.sessionID],
			 "the working session has its own identity");
	MAD_PASS(working.sequence == 1 && working.revision == 100,
			 "the seeded working checkpoint starts its own durable sequence");
	MAD_PASS([working.checkpointURL.lastPathComponent isEqualToString: @"checkpoint-1.mad"],
			 "the seed does not reuse the old revision as a file name");
	MAD_PASS([store sessionsWithError: NULL].count == 1,
			 "the source session is not offered beside its replacement");

	MAD_PASS([store checkpointDocument: document session: working revision: 1 dirty: YES error: NULL],
			 "the recovered editor checkpoints a low process-local revision");
	MAD_PASS(working.sequence == 2, "the checkpoint advances the durable sequence");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:
			  [[[directory URLByAppendingPathComponent: working.sessionID isDirectory: YES]
				URLByAppendingPathComponent: @"checkpoint-2.mad"] path]],
			 "the second edit has its own checkpoint file");
	MADRecoverySession *afterFirstRecovery = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(afterFirstRecovery.revision == 1 && afterFirstRecovery.sequence == 2,
			 "the listing reports the new edit, not the old revision");

	NSURL *workingDirectory = [directory URLByAppendingPathComponent: working.sessionID isDirectory: YES];
	NSData *secondEditBytes = [NSData dataWithContentsOfURL:
		[workingDirectory URLByAppendingPathComponent: @"checkpoint-2.mad"] options: 0 error: NULL];
	MAD_PASS(MADRecoveryWriteLease(workingDirectory, @2147483647, @"2020-01-01T00:00:00Z"),
			 "the recovered editor is killed without saving");
	MADRecoverySession *listedAgain = [store sessionsWithError: NULL].firstObject;
	MAD_PASS([listedAgain.sessionID isEqualToString: working.sessionID],
			 "the killed working session is the one offered");
	MADRecoverySession *workingAgain = [store beginRecoveredSessionFromSession: listedAgain
																		  name: @"Second Crash"
																		 error: &error];
	MAD_PASS(workingAgain != nil, "the second crash is recovered again");
	if (workingAgain != nil) {
		MAD_PASS(workingAgain.sequence == 1 && workingAgain.revision == 1,
				 "the second replacement starts at its own sequence and keeps the latest revision");
		NSData *seed = [NSData dataWithContentsOfURL: workingAgain.checkpointURL options: 0 error: NULL];
		MAD_PASS(seed.length > 0 && [seed isEqualToData: secondEditBytes],
				 "the second recovery seeds the second edit, not the first");
		MAD_PASS([store sessionsWithError: NULL].count == 1,
				 "a second recovery still offers only one working session");
		MAD_PASS([store discardSession: workingAgain error: NULL],
				 "the recovered working session is discarded");
	}
	MAD_PASS([[NSData dataWithContentsOfURL: source] isEqualToData: archive],
			 "neither recovery rewrote the saved source");
	MADRecoveryTestRemove(directory);
}

/// A stale listing handle cannot discard or claim a session that a live handle
/// owns; the token, not the PID, distinguishes two handles in one process.
static void testClaimAndDiscardAreMutuallyExclusive(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Exclusive" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 4 dirty: YES error: NULL],
			 "the abandoned session has a checkpoint");
	NSURL *sessionDirectory = [directory URLByAppendingPathComponent: session.sessionID isDirectory: YES];
	MAD_PASS(MADRecoveryWriteLease(sessionDirectory, @2147483647, @"2020-01-01T00:00:00Z"),
			 "the owning process is killed");

	MADRecoverySession *stale = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(stale != nil && stale.ownerToken.length == 0,
			 "a listing handle carries no owner token");
	NSError *claimError = nil;
	MADRecoverySession *claimed = [store claimSessionWithIdentifier: session.sessionID error: &claimError];
	MAD_PASS(claimed != nil && claimed.ownerToken.length > 0,
			 "the first handle claims the abandoned session");
	NSError *staleDiscardError = nil;
	MAD_PASS(![store discardSession: stale error: &staleDiscardError] && staleDiscardError != nil,
			 "a stale handle cannot discard the successfully claimed checkpoint");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: claimed.checkpointURL.path],
			 "the successful claimant's checkpoint survives the stale discard");
	NSError *otherClaimError = nil;
	MAD_PASS([store claimSessionWithIdentifier: session.sessionID
									ownerToken: [[NSUUID UUID] UUIDString]
										 error: &otherClaimError] == nil && otherClaimError != nil,
			 "a distinct handle cannot adopt the same live checkpoint");
	// A second, unrelated session remains claimable and writable while the first
	// live checkpoint is owned by another handle: ownership is per session, not a
	// process-wide lock.
	MADRecoverySession *unrelated = [store beginSessionForDocumentURL: nil
																 name: @"Unrelated"
														   baseDigest: nil
																error: NULL];
	MAD_PASS([store checkpointDocument: document session: unrelated revision: 6 dirty: YES error: NULL],
			 "an unrelated session has its own checkpoint");
	MAD_PASS(MADRecoveryWriteLease([directory URLByAppendingPathComponent: unrelated.sessionID isDirectory: YES],
								   @2147483647, @"2020-01-01T00:00:00Z"),
			 "the unrelated session is abandoned");
	NSError *unrelatedError = nil;
	MADRecoverySession *unrelatedClaim = [store claimSessionWithIdentifier: unrelated.sessionID
																 ownerToken: [[NSUUID UUID] UUIDString]
																	  error: &unrelatedError];
	MAD_PASS(unrelatedClaim != nil, "an unrelated handle claims its own session");
	MAD_PASS(unrelatedClaim != nil &&
			 [store checkpointDocument: document session: unrelatedClaim revision: 7 dirty: YES error: NULL],
			 "the unrelated handle writes its own checkpoint");
	MAD_PASS([store discardSession: unrelatedClaim error: NULL],
			 "the unrelated handle discards its own session");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: claimed.checkpointURL.path],
			 "the unrelated session activity leaves the first live checkpoint intact");
	MAD_PASS([store discardSession: claimed error: NULL],
			 "the owning handle discards its own checkpoint");
	MAD_PASS(![manager fileExistsAtPath: sessionDirectory.path],
			 "the owned discard removes the session");

	// The reverse ordering: a stale discard that wins removes the session from
	// the claimable set, so a later claim cannot resurrect it.
	MADRecoverySession *second = [store beginSessionForDocumentURL: nil name: @"Discard First" baseDigest: nil error: NULL];
	MAD_PASS([store checkpointDocument: document session: second revision: 5 dirty: YES error: NULL],
			 "a second abandoned checkpoint is written");
	MAD_PASS(MADRecoveryWriteLease([directory URLByAppendingPathComponent: second.sessionID isDirectory: YES],
								   @2147483647, @"2020-01-01T00:00:00Z"),
			 "the second owner is killed");
	MADRecoverySession *secondListed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS([store discardSession: secondListed error: NULL],
			 "an abandoned session is discarded from its listing");
	NSError *afterDiscardError = nil;
	MAD_PASS([store claimSessionWithIdentifier: second.sessionID error: &afterDiscardError] == nil &&
			 afterDiscardError != nil,
			 "a claim after an atomic discard is refused");
	MADRecoveryTestRemove(directory);
}

/// Simultaneous claims serialize on the session lock: exactly one handle owns
/// the checkpoint, and only that handle can write the replacement.
static void testSimultaneousClaimsHaveOneWinner(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Race" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 8 dirty: YES error: NULL],
			 "the contested checkpoint is written");
	MAD_PASS(MADRecoveryWriteLease([directory URLByAppendingPathComponent: session.sessionID isDirectory: YES],
								   @2147483647, @"2020-01-01T00:00:00Z"),
			 "the contested session is abandoned");

	NSLock *counterLock = [[[NSLock alloc] init] autorelease];
	__block NSUInteger claims = 0;
	__block NSUInteger checkpoints = 0;
	dispatch_apply(8, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t iteration) {
		@autoreleasepool {
			MADDocumentRecoveryStore *threadStore =
				[[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
			NSError *error = nil;
			NSString *token = [[NSUUID UUID] UUIDString];
			MADRecoverySession *threadSession = [threadStore claimSessionWithIdentifier: session.sessionID
																			  ownerToken: token
																				   error: &error];
			if (threadSession == nil) return;
			MADRecoveryTestDocument *threadDocument = [[[MADRecoveryTestDocument alloc] init] autorelease];
			threadDocument.bytes = archive;
			BOOL wrote = [threadStore checkpointDocument: threadDocument
												 session: threadSession
												revision: (NSInteger)(200 + iteration)
												   dirty: YES
												   error: NULL];
			[counterLock lock];
			claims++;
			if (wrote) checkpoints++;
			[counterLock unlock];
		}
	});
	MAD_PASS(claims == 1, "exactly one simultaneous claim wins");
	MAD_PASS(checkpoints == 1, "only the winning handle writes a replacement checkpoint");
	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed != nil, "the contested session remains readable");
	MAD_PASS([manager fileExistsAtPath: listed.checkpointURL.path],
			 "the winner's checkpoint is the offered one");
	MADRecoveryTestRemove(directory);
}

/// An interrupted replacement is offered as exactly one session: before the
/// seed is durable the source remains; after it is durable only the replacement
/// remains, even without its discard marker.
static void testInterruptedReplacementOffersOneSession(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *source = [store beginSessionForDocumentURL: nil name: @"Interrupted" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: source revision: 12 dirty: YES error: NULL],
			 "the source session has a valid checkpoint");
	MAD_PASS(MADRecoveryWriteLease([directory URLByAppendingPathComponent: source.sessionID isDirectory: YES],
								   @2147483647, @"2020-01-01T00:00:00Z"),
			 "the replacement writer is interrupted");

	NSString *replacementID = [[NSUUID UUID] UUIDString];
	NSURL *replacementDirectory = [directory URLByAppendingPathComponent: replacementID isDirectory: YES];
	[manager createDirectoryAtURL: replacementDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	MAD_PASS(MADRecoveryWriteSessionMetadata(replacementDirectory, replacementID, @"Interrupted",
											  12, source.sessionID),
			 "the replacement metadata is durable before its seed");
	MAD_PASS(MADRecoveryWriteLease(replacementDirectory, @2147483647, @"2020-01-01T00:00:00Z"),
			 "the interrupted replacement is abandoned");
	NSArray<MADRecoverySession *> *beforeSeed = [store sessionsWithError: NULL];
	MAD_PASS(beforeSeed.count == 1 && [beforeSeed.firstObject.sessionID isEqualToString: source.sessionID],
			 "before the seed only the source recovery is offered");

	MAD_PASS([archive writeToURL: [replacementDirectory URLByAppendingPathComponent: @"checkpoint-1.mad"]
					 atomically: YES],
			 "the replacement seed becomes durable");
	NSArray<MADRecoverySession *> *afterSeed = [store sessionsWithError: NULL];
	MAD_PASS(afterSeed.count == 1 && [afterSeed.firstObject.sessionID isEqualToString: replacementID],
			 "after the seed only the replacement recovery is offered");
	MAD_PASS([store discardSession: afterSeed.firstObject error: NULL],
			 "the interrupted replacement can be discarded");
	MADRecoveryTestRemove(directory);
}

/// A failed checkpoint replacement leaves the prior valid edit in place, and an
/// untitled recovery keeps its nil source rather than inventing a file.
static void testFailedReplacementAndUntitledRecovery(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Untitled Crash" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 3 dirty: YES error: NULL],
			 "the prior untitled checkpoint is written");
	document.writeSucceeds = NO;
	NSError *writeError = nil;
	MAD_PASS(![store checkpointDocument: document session: session revision: 4 dirty: YES error: &writeError] &&
			 writeError != nil,
			 "an interrupted replacement write is refused with an error");
	document.writeSucceeds = YES;
	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed.revision == 3 && [manager fileExistsAtPath: listed.checkpointURL.path],
			 "the prior valid edit survives the failed replacement");
	MAD_PASS(MADRecoveryWriteLease([directory URLByAppendingPathComponent: session.sessionID isDirectory: YES],
								   @2147483647, @"2020-01-01T00:00:00Z"),
			 "the untitled editor is killed");
	MADRecoverySession *recovered = [store beginRecoveredSessionFromSession:
									 [store sessionsWithError: NULL].firstObject
									 name: @"Untitled Crash"
									error: NULL];
	MAD_PASS(recovered != nil && recovered.sourceURL == nil,
			 "an untitled crash restarts without a saved source");
	MAD_PASS([recovered.displayName isEqualToString: @"Untitled Crash"],
			 "the untitled recovery keeps its display name");
	MAD_PASS([store discardSession: recovered error: NULL], "the untitled recovery is discarded");
	MADRecoveryTestRemove(directory);
}

/// A failed replacement releases the recovered claim: the source checkpoint is
/// still present and another handle can claim it rather than inheriting a token
/// the failed caller never received.
static void testFailedReplacementLeavesTheSourceClaimable(void) {
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL: nil name: @"Failed Seed" baseDigest: nil error: NULL];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 9 dirty: YES error: NULL],
			 "the source checkpoint is written");
	NSURL *sessionDirectory = [directory URLByAppendingPathComponent: session.sessionID isDirectory: YES];
	MAD_PASS(MADRecoveryWriteLease(sessionDirectory, @2147483647, @"2020-01-01T00:00:00Z"),
			 "the source owner is killed");
	MADRecoverySession *listed = [store sessionsWithError: NULL].firstObject;
	MAD_PASS(listed != nil, "the source is offered for recovery");

	MADRecoveryFailingStore *failing =
		[[[MADRecoveryFailingStore alloc] initWithDirectory: directory] autorelease];
	NSError *seedError = nil;
	MAD_PASS([failing beginRecoveredSessionFromSession: listed name: @"Failed Seed" error: &seedError] == nil &&
			 seedError != nil,
			 "an injected seeded-session failure is reported");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: listed.checkpointURL.path],
			 "the failed replacement leaves the source checkpoint present");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:
			   [sessionDirectory URLByAppendingPathComponent: @"owner.json"].path],
			 "the failed replacement releases the claim lease");
	NSError *claimError = nil;
	MADRecoverySession *reclaimed = [store claimSessionWithIdentifier: session.sessionID
														  ownerToken: [[NSUUID UUID] UUIDString]
															   error: &claimError];
	MAD_PASS(reclaimed != nil, "another handle can claim the source after the failed replacement");
	MAD_PASS([store discardSession: reclaimed error: NULL], "the reclaimed source can be discarded");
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
	MAD_TEST(testInvalidSessionIsRefused),
	MAD_TEST(testSecondCrashPreservesTheNewerEdit),
	MAD_TEST(testClaimAndDiscardAreMutuallyExclusive),
	MAD_TEST(testSimultaneousClaimsHaveOneWinner),
	MAD_TEST(testInterruptedReplacementOffersOneSession),
	MAD_TEST(testFailedReplacementAndUntitledRecovery),
	MAD_TEST(testFailedReplacementLeavesTheSourceClaimable));
