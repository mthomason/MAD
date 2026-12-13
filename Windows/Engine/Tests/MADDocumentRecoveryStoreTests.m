//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRecoveryStoreTests.m
//  Windows/Engine/Tests
//
//  The shared recovery contract: a session identity and owner lease, complete
//  atomic checkpoints, bounded retention, discard, and a listing that offers
//  abandoned work without touching a live session.
//

#import "MADTestSupport.h"

#import <MAD/MADDocumentRecoveryStore.h>

@interface MADRecoveryTestDocument : NSObject <MADRecoveryWritableDocument>
@property (nonatomic, retain) NSData *bytes;
@end

@implementation MADRecoveryTestDocument
- (BOOL)writeToURL:(NSURL *)url
	  reproducible:(BOOL)__unused reproducible
			 error:(NSError *__autoreleasing *)__unused error {
	return [self.bytes writeToURL:url atomically:NO];
}
- (void)dealloc {
	[_bytes release];
	[super dealloc];
}
@end

static NSURL *MADRecoveryTestDirectory(void) {
	return [[NSURL fileURLWithPath:NSTemporaryDirectory()]
			URLByAppendingPathComponent:[NSString stringWithFormat:@"mad-recovery-%@", [[NSUUID UUID] UUIDString]]
							isDirectory:YES];
}

static void MADRecoveryTestRemove(NSURL *directory) {
	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

static void testCheckpointRetentionAndListing(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory:directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL:nil name:@"Untitled Draft" baseDigest:nil error:NULL];
	MAD_PASS(session != nil, "an untitled session starts");

	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = [@"first" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:1 dirty:YES error:NULL],
			 "the first checkpoint is written");
	document.bytes = [@"second" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:2 dirty:YES error:NULL],
			 "the second checkpoint is written");
	document.bytes = [@"third" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:3 dirty:YES error:NULL],
			 "the third checkpoint is written");

	NSArray<MADRecoverySession *> *sessions = [store sessionsWithError:NULL];
	MAD_PASS(sessions.count == 1, "one checkpointed session is listed");
	MADRecoverySession *listed = sessions.firstObject;
	MAD_PASS(listed.revision == 3, "the listing reports the newest revision");
	MAD_PASS(listed.byteCount == 5, "the listing reports the newest checkpoint size");
	MAD_PASS(listed.checkpointURL != nil, "the listing names a readable checkpoint");
	MAD_PASS(listed.live, "a session owned by this process is live");

	NSURL *sessionDirectory = [directory URLByAppendingPathComponent:session.sessionID isDirectory:YES];
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:sessionDirectory.path error:NULL];
	NSUInteger checkpoints = 0;
	for (NSString *name in names) {
		if ([name hasPrefix:@"checkpoint-"] && [name.pathExtension isEqualToString:@"mad"]) checkpoints++;
	}
	MAD_PASS(checkpoints == 2, "retention keeps the latest two checkpoints");
	if (checkpoints != 2) {
		fprintf(stderr, "        checkpoints=%lu names=%s\n", (unsigned long)checkpoints,
				[[names description] UTF8String]);
	}

	MAD_PASS([store discardSession:listed error:NULL], "the session is discarded");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:listed.checkpointURL.URLByDeletingLastPathComponent.path],
			 "discard removes the session directory");
	MADRecoveryTestRemove(directory);
}

static void testOnlyCompleteCheckpointsAreOffered(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory:directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL:nil name:@"No checkpoint" baseDigest:nil error:NULL];
	MAD_PASS(session != nil, "a session starts before its first checkpoint");
	[store touchSession:session error:NULL];
	MAD_PASS([store sessionsWithError:NULL].count == 0,
				   "a session without a checkpoint is not offered for recovery");
	MAD_PASS([store discardSession:session error:NULL], "the empty session is discarded");
	MADRecoveryTestRemove(directory);
}

static void testSourceIdentityAndDigestRoundTrip(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory:directory] autorelease];
	NSURL *source = [NSURL fileURLWithPath:@"/tmp/source.mad"];
	MADRecoverySession *session = [store beginSessionForDocumentURL:source
															   name:@"Source"
														 baseDigest:@"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
															  error:NULL];
	MAD_PASS(session != nil, "a saved-document session starts");
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = [@"bytes" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:7 dirty:NO error:NULL],
			 "a clean checkpoint is written");

	MADRecoverySession *listed = [store sessionsWithError:NULL].firstObject;
	MAD_PASS(listed != nil, "the checkpointed session is listed");
	MAD_PASS([listed.sourceURL.path isEqualToString:source.path],
			 "the source path round trips");
	MAD_PASS([listed.baseDigest isEqualToString:@"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"],
			 "the base digest round trips");
	MAD_PASS(listed.revision == 7, "the revision round trips");
	MAD_PASS(!listed.dirty, "the clean state round trips");
	MAD_PASS([store discardSession:listed error:NULL], "the session is discarded");
	MADRecoveryTestRemove(directory);
}


static void testMetadataCannotEscapeTheStore(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory:directory] autorelease];
	NSURL *sessionDirectory = [directory URLByAppendingPathComponent:@"not-a-session" isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:sessionDirectory
							 withIntermediateDirectories:YES attributes:nil error:NULL];
	NSData *metadata = [@"{\"version\":1,\"sessionId\":\"../../outside\",\"name\":\"escape\"}"
						dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([metadata writeToURL:[sessionDirectory URLByAppendingPathComponent:@"session.json"] atomically:NO],
			 "the malformed session metadata is written");
	MAD_PASS([store sessionsWithError:NULL].count == 0,
			 "metadata whose session id is not its directory is ignored");
	MADRecoveryTestRemove(directory);
}

static void testInvalidSessionIsRefused(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory:directory] autorelease];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = [@"bytes" dataUsingEncoding:NSUTF8StringEncoding];
	NSError *error = nil;
	MAD_PASS(![store checkpointDocument:document session:nil revision:1 dirty:YES error:&error],
			 "a checkpoint without a session is refused");
	MAD_PASS(error != nil, "the refusal carries an error");
	MADRecoveryTestRemove(directory);
}

MAD_TEST_MAIN("MADDocumentRecoveryStoreTests",
	MAD_TEST(testCheckpointRetentionAndListing),
	MAD_TEST(testOnlyCompleteCheckpointsAreOffered),
	MAD_TEST(testSourceIdentityAndDigestRoundTrip),
	MAD_TEST(testMetadataCannotEscapeTheStore),
	MAD_TEST(testInvalidSessionIsRefused));
