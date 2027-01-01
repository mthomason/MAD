//
//  MADDatabaseConnectionSqlite3.m
//  MAD
//
//  Created by Michael Thomason on 3/19/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDatabaseConnectionSqlite3.h"
#import "MADDatabaseSqlite3.h"
#import "MADDatabaseSqlite3SourceFile.h"
#import "MADVerifiedRowAccess.h"
#import <Foundation/NSBundle.h>
#import <Foundation/NSCoder.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSURL.h>

#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADApplicationProtocol.h>

#import <MADAPI/MADConnectionsPropertiesProtocol.h>

static BOOL MADSqliteFileIsValidNonEmptyAtPath(NSString *path) {
	// Resolution only chooses which candidate to prefer.  It must never remove
	// or replace a candidate (BUG-112): a zero-length, unreadable or non-regular
	// path is simply not selected here, and the final fallback still reports the
	// expected path so the connect step can explain the actual state.
	unsigned long long byteLength = 0;
	return MADSQLiteInspectSourceFile(path, &byteLength, NULL) == MADSQLiteSourceFileStateReadable;
}

static NSURL *MADSqliteDefaultApplicationSupportBaseDirectory(void) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *groupID = [MADApplication groupIdentifier];
#if __APPLE__
	if (groupID.length > 0 && [fm containerURLForSecurityApplicationGroupIdentifier:groupID] != nil) {
		return [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID:groupID];
	}
	return [MADURLFactory newURLForLocalApplicationSupportDirectory];
#else
	(void)fm;
	return [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID:groupID];
#endif
}

@interface MADDatabaseConnectionSqlite3VerifiedBinding : NSObject <MADVerifiedConnectionBinding>
@property (nonatomic, readwrite, copy, nullable) NSString *sqliteFilename;
@property (nonatomic, readwrite, copy, nullable) NSURL *boundDatabaseURL;
@property (nonatomic, readwrite, strong, nullable) id<MADVerifiedRowLease> lease;
@property (nonatomic, strong) NSLock *admissionLock;
@property (nonatomic, assign) BOOL consumed;
- (instancetype)initWithSQLiteFilename:(nullable NSString *)sqliteFilename
					  boundDatabaseURL:(nullable NSURL *)boundDatabaseURL
								 lease:(nullable id<MADVerifiedRowLease>)lease;
@end

@implementation MADDatabaseConnectionSqlite3VerifiedBinding
- (instancetype)initWithSQLiteFilename:(nullable NSString *)sqliteFilename
					  boundDatabaseURL:(nullable NSURL *)boundDatabaseURL
								 lease:(nullable id<MADVerifiedRowLease>)lease {
	if (self = [super init]) {
		_sqliteFilename = [sqliteFilename copy];
		_boundDatabaseURL = [boundDatabaseURL copy];
		_lease = lease;
		_admissionLock = [[NSLock alloc] init];
	}
	return self;
}
- (nullable id<MADVerifiedConnectionAdmission>)admitWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	[_admissionLock lock];
	BOOL alreadyConsumed = _consumed;
	if (!alreadyConsumed) _consumed = YES;
	[_admissionLock unlock];
	if (alreadyConsumed) {
		if (error != NULL) {
			NSString *reason = @"The verified connection configuration was already used or copied after admission.";
			*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
										 code:MADDatabaseSqlite3ErrorConnectFailed
									 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: reason,
			}];
		}
		return nil;
	}
	id<MADVerifiedRowLease> lease = self.lease;
	NSString *filename = self.sqliteFilename;
	NSURL *boundURL = self.boundDatabaseURL;
	if (lease == nil || filename.length == 0 || boundURL == nil) {
		if (error != NULL) {
			NSString *reason = @"The verified connection configuration is incomplete.";
			*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
										 code:MADDatabaseSqlite3ErrorConnectFailed
									 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: reason,
			}];
		}
		return nil;
	}
	return [lease admitConnectionWithSQLiteFilename:filename boundDatabaseURL:boundURL error:error];
}
@end

/// Decoded archive of a verified configuration cannot silently become an
/// ordinary pathname connection; it always refuses admission.
@interface MADDatabaseConnectionSqlite3ArchivedVerifiedBinding : NSObject <MADVerifiedConnectionBinding>
@end
@implementation MADDatabaseConnectionSqlite3ArchivedVerifiedBinding
- (nullable NSString *)sqliteFilename { return nil; }
- (nullable NSURL *)boundDatabaseURL { return nil; }
- (nullable id<MADVerifiedConnectionAdmission>)admitWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (error != NULL) {
		NSString *reason = @"An archived verified connection configuration cannot be restored.";
		*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
									 code:MADDatabaseSqlite3ErrorConnectFailed
								 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
			NSLocalizedFailureReasonErrorKey: reason,
		}];
	}
	return nil;
}
@end

static NSString * const MADDatabaseConnectionSqlite3ArchivedVerifiedKey = @"MADDatabaseConnectionSqlite3ArchivedVerified";

@interface MADDatabaseConnectionSqlite3 ()
@property (nonatomic, readwrite, strong, nullable) id<MADVerifiedConnectionBinding> verifiedBinding;
@end

@implementation MADDatabaseConnectionSqlite3

// A linked driver is a registered driver: the constructor learns Sqlite3 is here
// from this, not from an import (MADDatabaseDriverRegistry.h).
+ (void)load {
	[MADDatabaseDriverRegistry registerDriverClass: self];
}

+ (BOOL)supportsSecureCoding {
	return YES;
}

+ (MADDatabaseType)databaseType {
	return MADDatabaseTypeSqlite3;
}

+ (Class)databaseClass {
	return [MADDatabaseSqlite3 class];
}

+ (instancetype)newDatabaseConnectionWithHost:(NSString *__unused)host
									 database:(NSString *__unused)database
										 port:(NSInteger __unused)port {
	// A file-backed driver has no host to dial; the type-based constructor built an
	// empty connection for this type, and it still does.
	return [[self alloc] initWithUrl: nil];
}

+ (instancetype)newDatabaseConnectionWithURL:(NSURL *)url {
	return [[self alloc] initWithUrl: url];
}

@synthesize databaseUrl = _databaseUrl;

@dynamic identifier;

+ (NSURL *)resolvedDatabaseURLForCredentials:(NSObject <MADConnectionsPropertiesProtocol> *)credentals
								 documentURL:(NSURL *)documentURL {
	NSURL *defaultBaseDir = MADSqliteDefaultApplicationSupportBaseDirectory();
	if (credentals == nil) {
		return defaultBaseDir;
	}

	// 1. Exact path in credentals.host or credentals.database (if absolute and non-empty).
	if (credentals.host.length > 0 && [credentals.host hasPrefix:@"/"] && MADSqliteFileIsValidNonEmptyAtPath(credentals.host)) {
		return [NSURL fileURLWithPath:credentals.host isDirectory:NO];
	}
	if (credentals.database.length > 0 && [credentals.database hasPrefix:@"/"] && MADSqliteFileIsValidNonEmptyAtPath(credentals.database)) {
		return [NSURL fileURLWithPath:credentals.database isDirectory:NO];
	}

	// 1b. A relative stored path keeps its directory components next to the
	// document before the bare-basename sibling fallback can shadow it.
	if (documentURL.isFileURL) {
		NSArray<NSString *> *storedCandidates = @[
			credentals.host.length > 0 ? credentals.host : @"",
			credentals.database.length > 0 ? credentals.database : @"",
		];
		for (NSString *stored in storedCandidates) {
			if (stored.length == 0 || stored.isAbsolutePath) continue;
			NSURL *candidate = [[documentURL URLByDeletingLastPathComponent] URLByAppendingPathComponent: stored];
			if (MADSqliteFileIsValidNonEmptyAtPath(candidate.path)) return candidate;
		}
	}

	NSString *dbName = credentals.database.lastPathComponent;
	if (dbName.length == 0 && credentals.host.length > 0) {
		dbName = credentals.host.lastPathComponent;
	}

	// 2. Sibling file in the same directory as the .mad document.
	if (documentURL.isFileURL && dbName.length > 0) {
		NSURL *docDir = [documentURL URLByDeletingLastPathComponent];
		NSURL *siblingURL = [docDir URLByAppendingPathComponent:dbName isDirectory:NO];
		if (MADSqliteFileIsValidNonEmptyAtPath(siblingURL.path)) {
			return siblingURL;
		}
	}

	// 3. Local Application Support directory (group container and app-specific directory).
	if (dbName.length > 0) {
		NSURL *groupCandidate = [defaultBaseDir URLByAppendingPathComponent:dbName isDirectory:NO];
		if (MADSqliteFileIsValidNonEmptyAtPath(groupCandidate.path)) {
			return groupCandidate;
		}
#if __APPLE__
		NSURL *localAppSupport = [MADURLFactory newURLForLocalApplicationSupportDirectory];
		if (localAppSupport != nil) {
			NSURL *localCandidate = [localAppSupport URLByAppendingPathComponent:dbName isDirectory:NO];
			if (MADSqliteFileIsValidNonEmptyAtPath(localCandidate.path)) {
				return localCandidate;
			}
		}
#endif
	}

	// 4. App bundle resource, if present.
	if (dbName.length > 0) {
		NSURL *bundled = [[NSBundle mainBundle] URLForResource:dbName.stringByDeletingPathExtension
												 withExtension:dbName.pathExtension];
		if (bundled != nil && MADSqliteFileIsValidNonEmptyAtPath(bundled.path)) {
			return bundled;
		}
	}

	// Fallback when no non-empty file was found at any candidate location: preserve
	// the expected path so error alerts and the "Locate File…" dialog report it clearly.
	if (credentals.host.length > 0 && [credentals.host hasPrefix:@"/"]) {
		return [NSURL fileURLWithPath:credentals.host isDirectory:NO];
	}
	if (credentals.database.length > 0 && [credentals.database hasPrefix:@"/"]) {
		return [NSURL fileURLWithPath:credentals.database isDirectory:NO];
	}
	if (documentURL.isFileURL && dbName.length > 0) {
		return [[documentURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:dbName isDirectory:NO];
	}
	return dbName.length > 0 ? [defaultBaseDir URLByAppendingPathComponent:dbName isDirectory:NO] : defaultBaseDir;
}

+ (instancetype)newDatabaseConnection:(NSObject <MADConnectionsPropertiesProtocol> *)credentals
						  documentURL:(NSURL *)documentURL {
	NSURL *dbUrl = [self resolvedDatabaseURLForCredentials:credentals documentURL:documentURL];
	return [[self alloc] initWithUrl:dbUrl];
}

+ (instancetype)newDatabaseConnection:(NSObject <MADConnectionsPropertiesProtocol> *)credentals {
	return [self newDatabaseConnection:credentals documentURL:nil];
}

- (instancetype)initWithUrl:(NSURL *)url {
	if (self = [super init]) {
		_databaseUrl = url.copy;
		_databaseType = MADDatabaseTypeSqlite3;
	}
	return self;
}

- (instancetype)initWithVerifiedBinding:(id<MADVerifiedConnectionBinding>)binding {
	if (self = [super init]) {
		_databaseUrl = [binding.boundDatabaseURL copy];
		_databaseType = MADDatabaseTypeSqlite3;
		_verifiedBinding = binding;
	}
	return self;
}

- (instancetype)initWithVerifiedSQLiteFilename:(NSString *)sqliteFilename
							  boundDatabaseURL:(NSURL *)boundDatabaseURL
								 verifiedLease:(id<MADVerifiedRowLease>)lease {
	MADDatabaseConnectionSqlite3VerifiedBinding *binding =
		[[MADDatabaseConnectionSqlite3VerifiedBinding alloc] initWithSQLiteFilename:sqliteFilename
																   boundDatabaseURL:boundDatabaseURL
																			   lease:lease];
	return [self initWithVerifiedBinding:binding];
}

- (nullable NSString *)verifiedSQLiteFilename {
	return self.verifiedBinding.sqliteFilename;
}

- (nullable id<MADVerifiedRowLease>)verifiedLease {
	id<MADVerifiedConnectionBinding> binding = self.verifiedBinding;
	if ([binding isKindOfClass:[MADDatabaseConnectionSqlite3VerifiedBinding class]]) {
		return ((MADDatabaseConnectionSqlite3VerifiedBinding *)binding).lease;
	}
	return nil;
}

- (instancetype)copyWithZone:(NSZone *)zone {
	if (self.verifiedBinding != nil) {
		// Copies share the one-use verified binding; only one copied configuration
		// can ever obtain a live admission from the owner.
		return [[[self class] allocWithZone:zone] initWithVerifiedBinding:self.verifiedBinding];
	}
	id copy = [[[self class] allocWithZone:zone] initWithUrl:self.databaseUrl];
	return copy;
}

- (void)encodeWithCoder:(NSCoder *)coder {
	[super encodeWithCoder: coder];
	[coder encodeObject:_databaseUrl forKey:NSStringFromSelector(@selector(databaseUrl))];
	if (self.verifiedBinding != nil) {
		[coder encodeBool:YES forKey:MADDatabaseConnectionSqlite3ArchivedVerifiedKey];
	}
}

- (instancetype)initWithCoder:(NSCoder *)decoder {
	if (self = [super initWithCoder: decoder]) {
		_databaseUrl = [decoder decodeObjectOfClass:[NSURL class]
											forKey:NSStringFromSelector(@selector(databaseUrl))];
		if ([decoder decodeBoolForKey:MADDatabaseConnectionSqlite3ArchivedVerifiedKey]) {
			_verifiedBinding = [[MADDatabaseConnectionSqlite3ArchivedVerifiedBinding alloc] init];
		}
	}
	return self;
}

- (NSString *)connectionString {
	if (!_connectionString) {
		_connectionString = [[NSString alloc] initWithFormat:@"(%@)[%@]",
							 self.identifier, self.databaseUrl];
	}
	return _connectionString;
;
}

- (NSString *)identifier {
	return [[self class] Identifier];
}

+ (NSString *)Identifier {
	return @"Sqlite 3";
}

- (MADDatabaseType)databaseType {
	return _databaseType;
}

- (BOOL)requiresCredentials {
	return NO;
}

@end
