//
//  MADLocalFileCoordinatorTests.m
//  MADFileManagerTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for MADLocalFileCoordinator.  The coordinator works against the
//  App Group's Documents directory -- that is baked into MADURLFactory and
//  cannot be redirected -- so every test claims a private path extension
//  (a UUID-suffixed one) and creates/removes only files carrying it.
//
//  Two former defects are now pinned as corrected:
//    - -removeFileAtURL: reports the deleted URL in removedURLs, not updatedURLs.
//    - -documentsDirectory accepts the protocol's setter and returns the override.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADApplication.h>

#import "MADFileCoordinatorDelegate.h"
#import "MADLocalFileCoordinator.h"

// Implemented but not declared in the header.
@interface MADLocalFileCoordinator (TestAccess)
- (id)debugQuickLookObject;
@end

#pragma mark - Test delegate

@interface MADRecordingFileCoordinatorDelegate : NSObject <MADFileCoordinatorDelegate>

@property (nonatomic, strong) NSArray *lastInsertedURLs;
@property (nonatomic, strong) NSArray *lastRemovedURLs;
@property (nonatomic, strong) NSArray *lastUpdatedURLs;
@property (nonatomic, strong) NSError *lastFailureError;
@property (nonatomic, strong) XCTestExpectation *expectation;
@property (nonatomic, assign) NSUInteger updateCount;
@property (nonatomic, assign) NSUInteger failureCount;

@end

@implementation MADRecordingFileCoordinatorDelegate {
	BOOL _fulfilled;
}

- (void)recordAndFulfill {
	if (!_fulfilled && self.expectation != nil) {
		_fulfilled = YES;
		[self.expectation fulfill];
	}
}

- (void)fileCoordinatorDidUpdateContentsWithInsertedURLs:(NSArray *)insertedURLs
											 removedURLs:(NSArray *)removedURLs
											 updatedURLs:(NSArray *)updatedURLs {
	self.lastInsertedURLs = insertedURLs;
	self.lastRemovedURLs = removedURLs;
	self.lastUpdatedURLs = updatedURLs;
	self.updateCount++;
	[self recordAndFulfill];
}

- (void)fileCoordinatorDidUpdateContentsWithInsertedMetaDatum:(NSArray *)insertedMetaDatum
											 removedMetaDatum:(NSArray *)removedMetaDatum
											 updatedMetaDatum:(NSArray *)updatedMetaDatum
												   completion:(void (^)(BOOL success, NSError *error))completion { }

- (void)fileCoordinatorDidFailRemovingFileAtURL:(NSURL *)URL withError:(NSError *)error {
	self.lastFailureError = error;
	self.failureCount++;
	[self recordAndFulfill];
}

- (void)fileCoordinatorDidFailDuplicatingFileAtURL:(NSURL *)URL withError:(NSError *)error {
	self.lastFailureError = error;
	self.failureCount++;
	[self recordAndFulfill];
}

- (void)fileCoordinatorDidFailRenamingFileAtURL:(NSURL *)URL withError:(NSError *)error {
	self.lastFailureError = error;
	self.failureCount++;
	[self recordAndFulfill];
}

- (void)fileCoordinatorDidFailCreatingFileAtURL:(NSURL *)URL withError:(NSError *)error {
	self.lastFailureError = error;
	self.failureCount++;
	[self recordAndFulfill];
}

@end

#pragma mark - Tests

@interface MADLocalFileCoordinatorTests : XCTestCase

@property (nonatomic, copy) NSString *extensionName;
@property (nonatomic, strong) MADRecordingFileCoordinatorDelegate *delegate;

@end

@implementation MADLocalFileCoordinatorTests

- (void)setUp {
	[super setUp];
	self.extensionName = [@"mft" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
	self.delegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
}

- (void)tearDown {
	NSURL *documents = [[NSFileManager defaultManager]
						containerURLForSecurityApplicationGroupIdentifier:[MADApplication groupIdentifier]];
	documents = [documents URLByAppendingPathComponent:@"Documents" isDirectory:YES];
	NSArray <NSURL *> *contents = documents ? [[NSFileManager defaultManager] contentsOfDirectoryAtURL:documents
																			includingPropertiesForKeys:nil
																							   options:0
																								 error:NULL] : @[];
	for (NSURL *URL in contents) {
		if ([URL.pathExtension isEqualToString:self.extensionName]) {
			[[NSFileManager defaultManager] removeItemAtURL:URL error:NULL];
		}
	}
	self.delegate = nil;
	self.extensionName = nil;
	[super tearDown];
}

- (MADLocalFileCoordinator *)coordinator {
	return [[MADLocalFileCoordinator alloc] initWithPathExtension:self.extensionName
													   identifier:[MADApplication groupIdentifier]
										  firstQueryUpdateHandler:nil];
}

- (NSURL *)writeFileNamed:(NSString *)name {
	NSURL *URL = [self.coordinator.documentsDirectory URLByAppendingPathComponent:name];
	[@"report" writeToURL:URL atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	return URL;
}

- (NSURL *)documentURLForName:(NSString *)name {
	return [[self.coordinator.documentsDirectory URLByAppendingPathComponent:name]
			URLByAppendingPathExtension:self.extensionName];
}

- (void)waitForTheDelegate {
	[self waitForExpectations:@[self.delegate.expectation] timeout:5.0];
}

#pragma mark - Initialization

- (void)testInitTargetsTheGroupDocumentsDirectory {
	MADLocalFileCoordinator *coordinator = [self coordinator];

	NSURL *container = [[NSFileManager defaultManager]
						containerURLForSecurityApplicationGroupIdentifier:[MADApplication groupIdentifier]];
	XCTAssertNotNil(container);
	XCTAssertTrue([coordinator.documentsDirectory.path hasPrefix:(container.path ?: @"")]);
	XCTAssertEqualObjects(coordinator.documentsDirectory.lastPathComponent, @"Documents");
}

- (void)testDocumentsDirectorySetterIsHonored {
	// The protocol declares documentsDirectory readwrite; a value set through it
	// is returned by the getter instead of the App Group's derived directory.
	MADLocalFileCoordinator *coordinator = [self coordinator];
	NSURL *override = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
					   URLByAppendingPathComponent:@"override" isDirectory:YES];

	XCTAssertTrue([coordinator respondsToSelector:@selector(setDocumentsDirectory:)]);
	coordinator.documentsDirectory = override;
	XCTAssertEqualObjects(coordinator.documentsDirectory, override);
}

- (void)testDebugQuickLookObjectListsTheGroupAndContents {
	MADLocalFileCoordinator *coordinator = [self coordinator];

	NSString *debug = [coordinator debugQuickLookObject];
	XCTAssertTrue([debug containsString:[[NSStringFromClass([MADLocalFileCoordinator class]) uppercaseString] copy]]);
	XCTAssertTrue([debug containsString:[MADApplication groupIdentifier]]);
	XCTAssertTrue([debug containsString:@"Current contents:"]);
}

#pragma mark - canCreateFileWithName:extention:fileGroup:

- (void)testAnEmptyNameCannotBeCreated {
	MADLocalFileCoordinator *coordinator = [self coordinator];

	XCTAssertFalse([coordinator canCreateFileWithName:@""
											extention:self.extensionName
											fileGroup:[MADApplication groupIdentifier]]);
}

- (void)testAFreshNameCanBeCreatedAndAnExistingOneCannot {
	MADLocalFileCoordinator *coordinator = [self coordinator];

	XCTAssertTrue([coordinator canCreateFileWithName:@"Fresh"
										   extention:self.extensionName
										   fileGroup:[MADApplication groupIdentifier]]);

	[self writeFileNamed:[@"Fresh" stringByAppendingPathExtension:self.extensionName]];

	XCTAssertFalse([coordinator canCreateFileWithName:@"Fresh"
											extention:self.extensionName
											fileGroup:[MADApplication groupIdentifier]]);
}

#pragma mark - refresh

- (void)testRefreshReportsANewFileAsInsertedAndRunsTheFirstQueryHandler {
	MADLocalFileCoordinator *coordinator = [self coordinator];
	coordinator.delegate = self.delegate;

	NSURL *inserted = [self writeFileNamed:[@"One" stringByAppendingPathExtension:self.extensionName]];

	XCTestExpectation *handlerCalled = [self expectationWithDescription:@"first query handler"];
	MADLocalFileCoordinator *handlerCoordinator =
		[[MADLocalFileCoordinator alloc] initWithPathExtension:self.extensionName
													identifier:[MADApplication groupIdentifier]
									   firstQueryUpdateHandler:^{
			[handlerCalled fulfill];
		}];
	handlerCoordinator.delegate = self.delegate;

	self.delegate.expectation = [self expectationWithDescription:@"contents updated"];
	[handlerCoordinator refresh];
	[self waitForTheDelegate];

	XCTAssertEqualObjects(self.delegate.lastInsertedURLs, @[inserted]);
	XCTAssertEqualObjects(self.delegate.lastRemovedURLs, @[]);
	XCTAssertEqualObjects(self.delegate.lastUpdatedURLs, @[]);

	[self waitForExpectations:@[handlerCalled] timeout:5.0];
}

- (void)testRefreshReportsARemovedFileWhenFilesRemain {
	MADLocalFileCoordinator *coordinator = [self coordinator];
	coordinator.delegate = self.delegate;

	NSURL *first = [self writeFileNamed:[@"First" stringByAppendingPathExtension:self.extensionName]];
	NSURL *second = [self writeFileNamed:[@"Second" stringByAppendingPathExtension:self.extensionName]];

	self.delegate.expectation = [self expectationWithDescription:@"initial contents"];
	[coordinator refresh];
	[self waitForTheDelegate];
	XCTAssertEqual(self.delegate.lastInsertedURLs.count, (NSUInteger)2);

	[[NSFileManager defaultManager] removeItemAtURL:first error:NULL];

	MADRecordingFileCoordinatorDelegate *delegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
	delegate.expectation = [self expectationWithDescription:@"removal reported"];
	coordinator.delegate = delegate;
	[coordinator refresh];
	[self waitForExpectations:@[delegate.expectation] timeout:5.0];

	XCTAssertEqualObjects(delegate.lastRemovedURLs, @[first]);
	XCTAssertEqualObjects(delegate.lastInsertedURLs, @[]);
	XCTAssertEqual(delegate.lastUpdatedURLs.count, (NSUInteger)0);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:(second.path ?: @"")]);
}

- (void)testRefreshIsSilentWhenTheLastMatchingFileIsGone {
	// Quirk: an empty result set skips the whole comparison block, so losing the
	// last matching file produces no delegate callback at all.
	MADLocalFileCoordinator *coordinator = [self coordinator];
	coordinator.delegate = self.delegate;

	NSURL *only = [self writeFileNamed:[@"Only" stringByAppendingPathExtension:self.extensionName]];

	self.delegate.expectation = [self expectationWithDescription:@"initial contents"];
	[coordinator refresh];
	[self waitForTheDelegate];
	XCTAssertEqual(self.delegate.updateCount, (NSUInteger)1);

	[[NSFileManager defaultManager] removeItemAtURL:only error:NULL];

	MADRecordingFileCoordinatorDelegate *delegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
	coordinator.delegate = delegate;
	[coordinator refresh];

	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	XCTAssertEqual(delegate.updateCount, (NSUInteger)0);
}

#pragma mark - remove / duplicate / rename

- (void)testRemoveReportsTheURLAsRemoved {
	// The success branch reports the deleted URL in removedURLs, not updatedURLs.
	MADLocalFileCoordinator *coordinator = [self coordinator];
	coordinator.delegate = self.delegate;

	NSURL *URL = [self writeFileNamed:[@"Doomed" stringByAppendingPathExtension:self.extensionName]];

	self.delegate.expectation = [self expectationWithDescription:@"remove completed"];
	[coordinator removeFileAtURL:URL];
	[self waitForTheDelegate];

	XCTAssertEqualObjects(self.delegate.lastRemovedURLs, @[URL]);
	XCTAssertEqualObjects(self.delegate.lastUpdatedURLs, @[]);
	XCTAssertEqualObjects(self.delegate.lastInsertedURLs, @[]);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:(URL.path ?: @"")]);
}

- (void)testRemoveOfAMissingFileReportsAFailure {
	MADLocalFileCoordinator *coordinator = [self coordinator];
	coordinator.delegate = self.delegate;

	NSURL *URL = [self documentURLForName:@"NeverWritten"];

	self.delegate.expectation = [self expectationWithDescription:@"remove failed"];
	[coordinator removeFileAtURL:URL];
	[self waitForTheDelegate];

	XCTAssertEqual(self.delegate.failureCount, (NSUInteger)1);
	XCTAssertNotNil(self.delegate.lastFailureError);
	XCTAssertEqual(self.delegate.updateCount, (NSUInteger)0);
}

- (void)testDuplicateReportsTheCopyAsInserted {
	MADLocalFileCoordinator *coordinator = [self coordinator];
	coordinator.delegate = self.delegate;

	NSURL *URL = [self writeFileNamed:[@"Original" stringByAppendingPathExtension:self.extensionName]];

	self.delegate.expectation = [self expectationWithDescription:@"duplicate completed"];
	[coordinator duplicateFileAtURL:URL];
	[self waitForTheDelegate];

	XCTAssertEqual(self.delegate.lastInsertedURLs.count, (NSUInteger)1);
	NSURL *copy = self.delegate.lastInsertedURLs.firstObject;
	XCTAssertNotEqualObjects(copy, URL);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:(copy.path ?: @"")]);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:(URL.path ?: @"")]);
}

- (void)testRenameReportsTheOldURLRemovedAndTheNewURLInserted {
	MADLocalFileCoordinator *coordinator = [self coordinator];
	coordinator.delegate = self.delegate;

	NSURL *URL = [self writeFileNamed:[@"Before" stringByAppendingPathExtension:self.extensionName]];

	self.delegate.expectation = [self expectationWithDescription:@"rename completed"];
	[coordinator renameFileAtURL:URL toName:@"After"];
	[self waitForTheDelegate];

	XCTAssertEqual(self.delegate.lastRemovedURLs.count, (NSUInteger)1);
	XCTAssertEqual(self.delegate.lastInsertedURLs.count, (NSUInteger)1);
	NSURL *renamed = self.delegate.lastInsertedURLs.firstObject;
	XCTAssertEqualObjects(renamed.pathExtension, self.extensionName);
	XCTAssertEqualObjects(renamed.lastPathComponent.stringByDeletingPathExtension, @"After");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:(renamed.path ?: @"")]);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:(URL.path ?: @"")]);
}


- (void)testCreateURLWithNameCreatesAndRefusesExisting {
	NSFileManager *manager = [NSFileManager defaultManager];
	MADLocalFileCoordinator *coordinator = [self coordinator];
	MADRecordingFileCoordinatorDelegate *delegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
	delegate.expectation = [self expectationWithDescription:@"fresh create reported"];
	coordinator.delegate = delegate;
	NSURL *expected = [self documentURLForName:@"Created"];
	[coordinator createURLWithName:@"Created" extention:self.extensionName fileGroup:[MADApplication groupIdentifier]];
	[self waitForExpectations:@[delegate.expectation] timeout:10.0];
	XCTAssertEqual(delegate.updateCount, (NSUInteger)1);
	XCTAssertEqual(delegate.failureCount, (NSUInteger)0);
	XCTAssertTrue([delegate.lastInsertedURLs containsObject:expected]);
	XCTAssertTrue([manager fileExistsAtPath:expected.path]);

	NSData *sentinel = [@"created-file-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:expected options:NSDataWritingAtomic error:NULL]);
	MADRecordingFileCoordinatorDelegate *refusingDelegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
	refusingDelegate.expectation = [self expectationWithDescription:@"existing create refused"];
	coordinator.delegate = refusingDelegate;
	[coordinator createURLWithName:@"Created" extention:self.extensionName fileGroup:[MADApplication groupIdentifier]];
	[self waitForExpectations:@[refusingDelegate.expectation] timeout:10.0];
	XCTAssertEqual(refusingDelegate.failureCount, (NSUInteger)1);
	XCTAssertNotNil(refusingDelegate.lastFailureError);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:expected], sentinel);
	[manager removeItemAtURL:expected error:NULL];

	MADRecordingFileCoordinatorDelegate *retryDelegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
	retryDelegate.expectation = [self expectationWithDescription:@"retry create reported"];
	coordinator.delegate = retryDelegate;
	[coordinator createURLWithName:@"Created" extention:self.extensionName fileGroup:[MADApplication groupIdentifier]];
	[self waitForExpectations:@[retryDelegate.expectation] timeout:10.0];
	XCTAssertEqual(retryDelegate.updateCount, (NSUInteger)1);
	XCTAssertTrue([manager fileExistsAtPath:expected.path]);
}

- (void)testConcurrentCreateURLWithNameOnlyOneWins {
	MADLocalFileCoordinator *first = [self coordinator];
	MADLocalFileCoordinator *second = [self coordinator];
	MADRecordingFileCoordinatorDelegate *firstDelegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
	MADRecordingFileCoordinatorDelegate *secondDelegate = [[MADRecordingFileCoordinatorDelegate alloc] init];
	firstDelegate.expectation = [self expectationWithDescription:@"first create reported"];
	secondDelegate.expectation = [self expectationWithDescription:@"second create reported"];
	first.delegate = firstDelegate;
	second.delegate = secondDelegate;
	[first createURLWithName:@"RaceCreate" extention:self.extensionName fileGroup:[MADApplication groupIdentifier]];
	[second createURLWithName:@"RaceCreate" extention:self.extensionName fileGroup:[MADApplication groupIdentifier]];
	[self waitForExpectations:@[firstDelegate.expectation, secondDelegate.expectation] timeout:15.0];
	NSInteger wins = (firstDelegate.updateCount == 1 ? 1 : 0) + (secondDelegate.updateCount == 1 ? 1 : 0);
	NSInteger refusals = (firstDelegate.failureCount == 1 ? 1 : 0) + (secondDelegate.failureCount == 1 ? 1 : 0);
	XCTAssertEqual(wins, (NSInteger)1);
	XCTAssertEqual(refusals, (NSInteger)1);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self documentURLForName:@"RaceCreate"].path]);
}

@end
