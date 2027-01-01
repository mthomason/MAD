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
#include <sys/stat.h>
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


static BOOL MADRecoveryTestCreateDirectoryLink(NSURL *linkURL, NSURL *targetURL) {
#if defined(_WIN32)
	const char *linkUTF8 = linkURL.path.UTF8String;
	const char *targetUTF8 = targetURL.path.UTF8String;
	int linkLength = linkUTF8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, linkUTF8, -1, NULL, 0) : 0;
	int targetLength = targetUTF8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, targetUTF8, -1, NULL, 0) : 0;
	if (linkLength <= 0 || targetLength <= 0) return NO;
	wchar_t *linkWide = calloc((size_t)linkLength, sizeof(wchar_t));
	wchar_t *targetWide = calloc((size_t)targetLength, sizeof(wchar_t));
	BOOL ok = NO;
	if (linkWide != NULL && targetWide != NULL &&
		MultiByteToWideChar(CP_UTF8, 0, linkUTF8, -1, linkWide, linkLength) > 0 &&
		MultiByteToWideChar(CP_UTF8, 0, targetUTF8, -1, targetWide, targetLength) > 0) {
		ok = CreateSymbolicLinkW(linkWide, targetWide,
								 SYMBOLIC_LINK_FLAG_DIRECTORY | SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE) != 0;
		if (!ok) {
			// Directory junctions are reparse points creatable without the
			// symbolic-link privilege; use one as the disposable fixture.
			wchar_t command[4096];
			if (swprintf(command, 4096, L"cmd.exe /c mklink /J \"%ls\" \"%ls\"",
						 linkWide, targetWide) > 0) {
				ok = _wsystem(command) == 0 && GetFileAttributesW(linkWide) != INVALID_FILE_ATTRIBUTES;
			}
		}
	}
	free(linkWide);
	free(targetWide);
	return ok;
#else
	return symlink(targetURL.path.fileSystemRepresentation, linkURL.path.fileSystemRepresentation) == 0;
#endif
}

static void testRecoveryRootBoundaryAndUnsafeLinks(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;

	// A recovery root that is itself a symbolic link / reparse point must be
	// refused without modifying or creating anything in the link target.
	NSURL *parent = MADRecoveryTestDirectory();
	MAD_PASS([manager createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the unsafe-root fixture parent exists");
	NSURL *target = [parent URLByAppendingPathComponent:@"target" isDirectory:YES];
	MAD_PASS([manager createDirectoryAtURL:target withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the link target exists");
	NSData *sentinel = [@"target-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	NSURL *targetSentinel = [target URLByAppendingPathComponent:@"keep.txt"];
	MAD_PASS([sentinel writeToURL:targetSentinel options:0 error:NULL], "the target sentinel exists");
#if !defined(_WIN32)
	MAD_PASS(chmod(target.path.fileSystemRepresentation, 0755) == 0, "the link target starts permissive");
#endif
	NSURL *linkedRoot = [parent URLByAppendingPathComponent:@"linked-root" isDirectory:YES];
	BOOL linkCreated = MADRecoveryTestCreateDirectoryLink(linkedRoot, target);
	if (!linkCreated) {
		MAD_NEED(NO, @"a disposable directory symbolic link/junction could not be created on this host");
	} else {
		MADDocumentRecoveryStore *linkStore = [[[MADDocumentRecoveryStore alloc] initWithDirectory: linkedRoot] autorelease];
		NSError *linkError = nil;
		MADRecoverySession *linkSession = [linkStore beginSessionForDocumentURL:nil name:@"Unsafe Link" baseDigest:nil error:&linkError];
		MAD_PASS(linkSession == nil && linkError != nil,
				 "beginning a session through a symbolic-link/reparse recovery root fails with an error");
		MAD_PASS([manager fileExistsAtPath:targetSentinel.path] &&
				 [[NSData dataWithContentsOfURL:targetSentinel] isEqualToData:sentinel],
				 "the recovery-root link target sentinel is unchanged");
#if !defined(_WIN32)
		struct stat info;
		MAD_PASS(lstat(target.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0755,
				 "the recovery-root link target permissions are unchanged");
#endif
		[manager removeItemAtURL:linkedRoot error:NULL];
	}

	// A recognized session-shaped directory that is a symbolic link/reparse
	// point must not be followed or hardened; preparation fails and retry works
	// after removing only the link itself.
	NSURL *root = [parent URLByAppendingPathComponent:@"real-root" isDirectory:YES];
	MAD_PASS([manager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the real recovery root exists");
	NSURL *linkedSessionTarget = [parent URLByAppendingPathComponent:@"linked-session-target" isDirectory:YES];
	MAD_PASS([manager createDirectoryAtURL:linkedSessionTarget withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the linked session target exists");
	MAD_PASS([archive writeToURL:[linkedSessionTarget URLByAppendingPathComponent:@"checkpoint-1.mad"] atomically:YES],
			 "the linked target looks like a recovery session");
#if !defined(_WIN32)
	MAD_PASS(chmod(root.path.fileSystemRepresentation, 0755) == 0 &&
			 chmod(linkedSessionTarget.path.fileSystemRepresentation, 0755) == 0,
			 "the root and linked target start permissive");
#endif
	NSURL *sessionLink = [root URLByAppendingPathComponent:[[NSUUID UUID] UUIDString] isDirectory:YES];
	NSString *sessionID = sessionLink.lastPathComponent;
	if (!MADRecoveryTestCreateDirectoryLink(sessionLink, linkedSessionTarget)) {
		MAD_NEED(NO, @"a disposable session-shaped directory link could not be created on this host");
	} else {
		MADDocumentRecoveryStore *linkedChildStore = [[[MADDocumentRecoveryStore alloc] initWithDirectory: root] autorelease];
		NSError *linkedError = nil;
		MADRecoverySession *linkedSession = [linkedChildStore beginSessionForDocumentURL:nil name:@"Unsafe Child" baseDigest:nil error:&linkedError];
		MAD_PASS(linkedSession == nil && linkedError != nil,
				 "a session-shaped link under the recovery root refuses preparation with an error");
		MAD_PASS([[NSData dataWithContentsOfURL:[linkedSessionTarget URLByAppendingPathComponent:@"checkpoint-1.mad"]] isEqualToData:archive],
				 "the session-shaped link target checkpoint bytes are unchanged");
#if !defined(_WIN32)
		struct stat info;
		MAD_PASS(lstat(linkedSessionTarget.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0755 &&
				 lstat(root.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0700,
				 "only the recovery root is hardened; the link target retains its permissions");
#endif
		[manager removeItemAtURL:sessionLink error:NULL];
		MADDocumentRecoveryStore *retryStore = [[[MADDocumentRecoveryStore alloc] initWithDirectory: root] autorelease];
		MADRecoverySession *retrySession = [retryStore beginSessionForDocumentURL:nil name:@"After Link" baseDigest:nil error:NULL];
		MAD_PASS(retrySession != nil, "a fresh session starts after removing the unsafe session-shaped link");
		MAD_PASS(![retrySession.sessionID isEqualToString:sessionID],
				 "the new session does not reuse the removed link name");
	}
	[manager removeItemAtURL:parent error:NULL];
}

static void testMissingRecoveryChainIsPrivateFromCreation(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *parent = MADRecoveryTestDirectory();
	MAD_PASS([manager createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the missing-chain fixture parent exists");
#if !defined(_WIN32)
	MAD_PASS(chmod(parent.path.fileSystemRepresentation, 0755) == 0, "the existing fixture parent is permissive");
#endif
	NSURL *root = [[parent URLByAppendingPathComponent:@"missing-a" isDirectory:YES]
				   URLByAppendingPathComponent:@"missing-b" isDirectory:YES];
	root = [root URLByAppendingPathComponent:@"recovery" isDirectory:YES];
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: root] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL:nil name:@"Chain" baseDigest:nil error:NULL];
	MAD_PASS(session != nil, "a session starts by creating a missing recovery chain");
#if !defined(_WIN32)
	struct stat info;
	NSURL *a = [parent URLByAppendingPathComponent:@"missing-a" isDirectory:YES];
	NSURL *b = [a URLByAppendingPathComponent:@"missing-b" isDirectory:YES];
	MAD_PASS(lstat(parent.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0755,
			 "the pre-existing parent retains its permissions");
	MAD_PASS(lstat(a.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0700 &&
			 lstat(b.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0700) == 0700 &&
			 lstat(root.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0700,
			 "every directory created for the missing recovery chain is 0700 from creation");
#endif
	MAD_PASS([store discardSession: session error:NULL], "the session on the new chain can be discarded");
	[manager removeItemAtURL:parent error:NULL];
}


static void testRecoveryOverrideAndConcurrentRootCreation(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	const char *rawOld = getenv("MAD_RECOVERY_DIR");
	NSString *oldOverride = rawOld != NULL ? [NSString stringWithUTF8String:rawOld] : nil;
	NSURL *parent = MADRecoveryTestDirectory();
	MAD_PASS([manager createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the override fixture parent exists");
	NSURL *overrideRoot = [parent URLByAppendingPathComponent:@"override-root" isDirectory:YES];
	NSURL *unrelated = [overrideRoot URLByAppendingPathComponent:@"unrelated" isDirectory:YES];
	MAD_PASS([manager createDirectoryAtURL:unrelated withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the override root has an unrelated sibling directory");
	NSData *sentinel = [@"override-keep" dataUsingEncoding:NSUTF8StringEncoding];
	NSURL *sentinelURL = [unrelated URLByAppendingPathComponent:@"keep.txt"];
	MAD_PASS([sentinel writeToURL:sentinelURL options:0 error:NULL], "the unrelated override sentinel exists");
#if !defined(_WIN32)
	MAD_PASS(chmod(overrideRoot.path.fileSystemRepresentation, 0755) == 0 &&
			 chmod(unrelated.path.fileSystemRepresentation, 0755) == 0,
			 "the override root and unrelated directory start permissive");
	MAD_PASS(setenv("MAD_RECOVERY_DIR", overrideRoot.path.UTF8String, 1) == 0, "the recovery override is set");
#else
	MAD_PASS(_putenv_s("MAD_RECOVERY_DIR", overrideRoot.path.UTF8String) == 0, "the recovery override is set");
#endif
	MADDocumentRecoveryStore *overrideStore = [[[MADDocumentRecoveryStore defaultStore] retain] autorelease];
	MAD_PASS_EQUAL(overrideStore.directory.path, overrideRoot.path, "defaultStore honors MAD_RECOVERY_DIR");
	MADRecoverySession *overrideSession = [overrideStore beginSessionForDocumentURL:nil name:@"Override" baseDigest:nil error:NULL];
	MAD_PASS(overrideSession != nil, "a session starts under the override root");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:sentinelURL], sentinel, "the unrelated override sentinel is unchanged");
#if !defined(_WIN32)
	struct stat info;
	MAD_PASS(lstat(overrideRoot.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0700 &&
			 lstat(unrelated.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0755,
			 "the override root is hardened while its unrelated child retains 0755");
	if (oldOverride != nil) setenv("MAD_RECOVERY_DIR", oldOverride.UTF8String, 1);
	else unsetenv("MAD_RECOVERY_DIR");
#else
	if (oldOverride != nil) _putenv_s("MAD_RECOVERY_DIR", oldOverride.UTF8String);
	else _putenv_s("MAD_RECOVERY_DIR", "");
#endif

	// Concurrent first sessions on the same missing root: one creates each
	// component, the others observe EEXIST and validate it without chmod'ing
	// unrelated or existing objects; every session still starts privately.
	NSURL *raceParent = MADRecoveryTestDirectory();
	MAD_PASS([manager createDirectoryAtURL:raceParent withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the concurrent-root fixture parent exists");
#if !defined(_WIN32)
	MAD_PASS(chmod(raceParent.path.fileSystemRepresentation, 0755) == 0, "the concurrent fixture parent is permissive");
#endif
	NSURL *raceRoot = [raceParent URLByAppendingPathComponent:@"concurrent-root" isDirectory:YES];
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	__block NSInteger started = 0;
	__block NSMutableArray *ids = [NSMutableArray array];
	for (NSUInteger i = 0; i < 4; i++) {
		dispatch_group_async(group, queue, ^{
			MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: raceRoot] autorelease];
			NSError *error = nil;
			MADRecoverySession *session = [store beginSessionForDocumentURL:nil name:@"Concurrent" baseDigest:nil error:&error];
			if (session != nil) {
				@synchronized (ids) {
					started++;
					[ids addObject:session.sessionID];
				}
			}
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	MAD_PASS(started == 4 && ids.count == 4, "all concurrent first sessions start (%ld of 4)",
			 (long)started);
#if !defined(_WIN32)
	struct stat raceInfo;
	MAD_PASS(lstat(raceParent.path.fileSystemRepresentation, &raceInfo) == 0 && (raceInfo.st_mode & 0777) == 0755,
			 "the existing concurrent fixture parent retains 0755");
	MAD_PASS(lstat(raceRoot.path.fileSystemRepresentation, &raceInfo) == 0 && (raceInfo.st_mode & 0777) == 0700,
			 "the concurrently created recovery root is 0700");
#endif
	[manager removeItemAtURL:parent error:NULL];
	[manager removeItemAtURL:raceParent error:NULL];
}


static void testRecoveryRootReplacementRefusesCheckpointAndRetry(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSData *archive = MADRecoveryFixtureBytes();
	MAD_NEED(archive.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (archive.length == 0) return;
	NSURL *parent = MADRecoveryTestDirectory();
	MAD_PASS([manager createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the root-replacement fixture parent exists");
	NSURL *root = [parent URLByAppendingPathComponent:@"real-root" isDirectory:YES];
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory: root] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL:nil name:@"Replacement" baseDigest:nil error:NULL];
	MAD_PASS(session != nil, "the replacement fixture session starts");
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = archive;
	MAD_PASS([store checkpointDocument: document session: session revision: 1 dirty: YES error:NULL],
			 "the first checkpoint is committed");
	NSURL *sessionDirectory = [root URLByAppendingPathComponent: session.sessionID isDirectory:YES];
	NSURL *firstCheckpoint = [sessionDirectory URLByAppendingPathComponent:@"checkpoint-1.mad"];
	NSData *firstBytes = [NSData dataWithContentsOfURL:firstCheckpoint];
	MAD_PASS(firstBytes != nil, "a first checkpoint can be read before the root replacement");

	NSURL *aside = [parent URLByAppendingPathComponent:@"real-root-aside" isDirectory:YES];
	MAD_PASS([manager moveItemAtURL:root toURL:aside error:NULL], "the real recovery root is moved aside");
	NSURL *target = [parent URLByAppendingPathComponent:@"replacement-target" isDirectory:YES];
	MAD_PASS([manager createDirectoryAtURL:target withIntermediateDirectories:YES attributes:nil error:NULL],
			 "the replacement link target exists");
	NSData *targetSentinel = [@"replacement-target-keep" dataUsingEncoding:NSUTF8StringEncoding];
	NSURL *targetSentinelURL = [target URLByAppendingPathComponent:@"keep.txt"];
	MAD_PASS([targetSentinel writeToURL:targetSentinelURL options:0 error:NULL], "the replacement target sentinel exists");
#if !defined(_WIN32)
	MAD_PASS(chmod(aside.path.fileSystemRepresentation, 0755) == 0 &&
			 chmod(target.path.fileSystemRepresentation, 0755) == 0,
			 "the real root and replacement target start permissive");
#endif
	if (!MADRecoveryTestCreateDirectoryLink(root, target)) {
		MAD_NEED(NO, @"a replacement directory symbolic link/junction could not be created on this host");
		[manager removeItemAtURL:aside error:NULL];
		[manager removeItemAtURL:parent error:NULL];
		return;
	}
	NSError *replaceError = nil;
	MAD_PASS(![store checkpointDocument: document session: session revision: 2 dirty: YES error:&replaceError] &&
			 replaceError != nil,
			 "writing a checkpoint through a root replaced by a link/reparse point fails meaningfully");
	NSURL *escapedSession = [target URLByAppendingPathComponent: session.sessionID isDirectory:YES];
	MAD_PASS(![manager fileExistsAtPath:escapedSession.path],
			 "no session directory or checkpoint is created in the link target");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:targetSentinelURL], targetSentinel,
				   "the link target sentinel bytes are unchanged");
	NSURL *asideCheckpoint = [[aside URLByAppendingPathComponent: session.sessionID isDirectory:YES]
		URLByAppendingPathComponent: @"checkpoint-1.mad"];
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:asideCheckpoint], firstBytes,
				   "the real session checkpoint remains unchanged while the root is unsafe");
	[manager removeItemAtURL:root error:NULL];
	MAD_PASS([manager moveItemAtURL:aside toURL:root error:NULL], "the real recovery root is restored");
	NSError *retryError = nil;
	MAD_PASS([store checkpointDocument: document session: session revision: 2 dirty: YES error:&retryError],
			 "checkpoint succeeds after the real root is restored: %s",
			 retryError ? retryError.localizedDescription.UTF8String : "none");
	MAD_PASS([store sessionsWithError:NULL].firstObject.revision == 2,
			 "the retried checkpoint is listed at the new revision");
	[manager removeItemAtURL:parent error:NULL];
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
	MAD_TEST(testFailedReplacementLeavesTheSourceClaimable),
	MAD_TEST(testRecoveryRootBoundaryAndUnsafeLinks),
	MAD_TEST(testMissingRecoveryChainIsPrivateFromCreation),
	MAD_TEST(testRecoveryOverrideAndConcurrentRootCreation),
	MAD_TEST(testRecoveryRootReplacementRefusesCheckpointAndRetry));
