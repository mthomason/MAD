//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRecoveryStoreTests.m
//  Linux/Tests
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
	MAD_PASS(session != nil);

	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = [@"first" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:1 dirty:YES error:NULL]);
	document.bytes = [@"second" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:2 dirty:YES error:NULL]);
	document.bytes = [@"third" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:3 dirty:YES error:NULL]);

	NSArray<MADRecoverySession *> *sessions = [store sessionsWithError:NULL];
	MAD_PASS_EQUAL((long)sessions.count, 1L);
	MADRecoverySession *listed = sessions.firstObject;
	MAD_PASS_EQUAL(listed.revision, 3L);
	MAD_PASS_EQUAL((long)listed.byteCount, 5L);
	MAD_PASS(listed.checkpointURL != nil);

	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory.path error:NULL];
	NSUInteger checkpoints = 0;
	for (NSString *name in names) {
		if ([name hasPrefix:@"checkpoint-"] && [name.pathExtension isEqualToString:@"mad"]) checkpoints++;
	}
	MAD_PASS_EQUAL((long)checkpoints, 2L);

	MAD_PASS([store discardSession:listed error:NULL]);
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:directory.path]);
	MADRecoveryTestRemove(directory);
}

static void testOnlyCompleteCheckpointsAreOffered(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory:directory] autorelease];
	MADRecoverySession *session = [store beginSessionForDocumentURL:nil name:@"No checkpoint" baseDigest:nil error:NULL];
	MAD_PASS(session != nil);
	[store touchSession:session error:NULL];
	MAD_PASS_EQUAL((long)[store sessionsWithError:NULL].count, 0L);
	MAD_PASS([store discardSession:session error:NULL]);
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
	MAD_PASS(session != nil);
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = [@"bytes" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([store checkpointDocument:document session:session revision:7 dirty:NO error:NULL]);

	MADRecoverySession *listed = [store sessionsWithError:NULL].firstObject;
	MAD_PASS(listed != nil);
	MAD_PASS([listed.sourceURL.path isEqualToString:source.path]);
	MAD_PASS([listed.baseDigest isEqualToString:@"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"]);
	MAD_PASS_EQUAL(listed.revision, 7L);
	MAD_PASS(!listed.dirty);
	MAD_PASS([store discardSession:listed error:NULL]);
	MADRecoveryTestRemove(directory);
}

static void testInvalidSessionIsRefused(void) {
	NSURL *directory = MADRecoveryTestDirectory();
	MADDocumentRecoveryStore *store = [[[MADDocumentRecoveryStore alloc] initWithDirectory:directory] autorelease];
	MADRecoveryTestDocument *document = [[[MADRecoveryTestDocument alloc] init] autorelease];
	document.bytes = [@"bytes" dataUsingEncoding:NSUTF8StringEncoding];
	NSError *error = nil;
	MAD_PASS(![store checkpointDocument:document session:nil revision:1 dirty:YES error:&error]);
	MAD_PASS(error != nil);
	MADRecoveryTestRemove(directory);
}

MAD_TEST_MAIN(
	MAD_TEST(testCheckpointRetentionAndListing),
	MAD_TEST(testOnlyCompleteCheckpointsAreOffered),
	MAD_TEST(testSourceIdentityAndDigestRoundTrip),
	MAD_TEST(testInvalidSessionIsRefused));
