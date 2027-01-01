//
//  MADDatabaseConnection.m
//  MAD
//
//  Created by Michael on 1/12/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADDatabaseConnection.h"
#import <Foundation/NSString.h>
#import <Foundation/NSCoder.h>
#import <Foundation/NSData.h>
#import <Foundation/NSError.h>
#import <Foundation/NSException.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADURLFactory.h>

static NSString * const MADDatabaseTrustErrorDomain = @"com.everydayapps.mad.database.transport";
static NSString * const MADVerifiedTrustCAPrefix = @"mad-verified-ca-";

static NSError *MADDatabaseTrustError(NSString *message) {
	return [NSError errorWithDomain: MADDatabaseTrustErrorDomain
							   code: 1
						   userInfo: @{ NSLocalizedDescriptionKey: message }];
}

NSString * _Nullable MADDatabaseVerifiedTrustCAPath(NSString * _Nullable caPath,
													NSString * _Nullable expectedSha256,
													NSError * _Nullable * _Nullable error) {
	if (caPath.length == 0) return nil;
	if (expectedSha256.length == 0) return caPath;
	NSData *data = [NSData dataWithContentsOfFile: caPath];
	if (data == nil) {
		if (error) *error = MADDatabaseTrustError(
			@"The TLS certificate authority bundle could not be read for the connection.");
		return nil;
	}
	NSString *actual = [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]];
	if (![actual.lowercaseString isEqualToString: expectedSha256.lowercaseString]) {
		if (error) *error = MADDatabaseTrustError(
			@"The TLS certificate authority bundle changed after it was authorized; retry with the current file.");
		return nil;
	}
	NSFileManager *manager = [NSFileManager defaultManager];
	NSString *temporaryRoot = [MADURLFactory newURLLocalTemporaryDirectory].path;
	NSString *directory = temporaryRoot.length > 0
		? [temporaryRoot stringByAppendingPathComponent:
		   [MADVerifiedTrustCAPrefix stringByAppendingString: NSUUID.UUID.UUIDString]]
		: nil;
	if (directory.length == 0) {
		if (error) *error = MADDatabaseTrustError(
			@"The verified TLS certificate bundle could not be staged.");
		return nil;
	}
	NSError *directoryError = nil;
	if (![manager createDirectoryAtPath: directory
			withIntermediateDirectories: YES
							 attributes: @{ NSFilePosixPermissions: @(0700) }
								  error: &directoryError]) {
		if (error) *error = directoryError ?: MADDatabaseTrustError(
			@"The verified TLS certificate bundle could not be staged.");
		return nil;
	}
	NSString *file = [directory stringByAppendingPathComponent: @"ca.pem"];
	NSError *writeError = nil;
	if (![data writeToFile: file options: 0 error: &writeError]) {
		[manager removeItemAtPath: directory error: NULL];
		if (error) *error = writeError ?: MADDatabaseTrustError(
			@"The verified TLS certificate bundle could not be staged.");
		return nil;
	}
	[manager setAttributes: @{ NSFilePosixPermissions: @(0600) } ofItemAtPath: file error: NULL];
	return file;
}

void MADDatabaseRemoveVerifiedTrustCA(NSString * _Nullable path) {
	if (path.length == 0) return;
	NSString *directory = path.stringByDeletingLastPathComponent;
	if (![directory.lastPathComponent hasPrefix: MADVerifiedTrustCAPrefix]) return;
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

@interface MADDatabaseConnection()
@property (readwrite, nonatomic, assign) BOOL requiresCredentials;
@property (readwrite, nonatomic, assign) MADDatabaseType databaseType;
@property (readwrite, nonatomic, copy) NSString *connectionString;
@property (readwrite, nonatomic, copy) NSString *identifier;
@end

@implementation MADDatabaseConnection

@synthesize databaseType = _databaseType;
@synthesize requiresCredentials = _requiresCredentials;
@synthesize connectionString = _connectionString;
@synthesize identifier = _identifier;

#pragma mark - NSSecureCoding

+ (BOOL)supportsSecureCoding { return YES; }

#pragma mark - NSCoding

- (instancetype)initWithCoder:(NSCoder *)decoder {
	if (self = [self init]) {
		_databaseType = (MADDatabaseType)[decoder decodeIntegerForKey:NSStringFromSelector(@selector(databaseType))];
		_connectionString = [decoder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(connectionString))];
		_requiresCredentials = [decoder decodeBoolForKey:NSStringFromSelector(@selector(requiresCredentials))];
		_identifier = [decoder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(identifier))];
	}
	return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
	[coder encodeInteger:_databaseType forKey:NSStringFromSelector(@selector(databaseType))];
	[coder encodeObject:_connectionString forKey:NSStringFromSelector(@selector(connectionString))];
	[coder encodeBool:_requiresCredentials forKey:NSStringFromSelector(@selector(requiresCredentials))];
	[coder encodeObject:_identifier forKey:NSStringFromSelector(@selector(identifier))];
}

#pragma mark - NSCopying

- (id)copyWithZone:(nullable NSZone *)zone {
	typeof(self) copy = [[[self class] allocWithZone:zone] init];
	if (copy) {
		copy->_databaseType = _databaseType;
		copy->_connectionString = [_connectionString copy];
		copy->_requiresCredentials = _requiresCredentials;
		copy->_identifier = [_identifier copy];
	}
	return copy;
}

#pragma mark - Factory Class Design

+ (NSString *)Identifier {
	NSAssert(NO, @"This is a factory class.  Don't call this.");
	return nil;
}

#pragma mark - Dynamic Property Handling

- (MADDatabaseType)databaseType {
	[self throwExceptionForUnimplementedProperty:_cmd];
	return MADDatabaseTypeUnknown;
}

- (NSString *)connectionString {
	[self throwExceptionForUnimplementedProperty:_cmd];
	return nil;
}

- (BOOL)requiresCredentials {
	[self throwExceptionForUnimplementedProperty:_cmd];
	return NO;
}

- (NSString *)identifier {
	[self throwExceptionForUnimplementedProperty:_cmd];
	return nil;
}

- (void)throwExceptionForUnimplementedProperty:(SEL)selector {
	NSString *reason = [NSString stringWithFormat:@"Subclasses must implement %@", NSStringFromSelector(selector)];
	@throw [NSException exceptionWithName:NSInternalInconsistencyException reason:reason userInfo:nil];
}


NSString * const MADDatabaseTransportUnsupportedErrorKey = @"MADDatabaseTransportUnsupported";

BOOL MADDatabaseTransportModeVerifies(NSString *mode) {
	NSString *value = mode.lowercaseString;
	return [value isEqualToString: @"verify-full"] || [value isEqualToString: @"verify-ca"];
}

BOOL MADDatabaseTransportModeEncrypts(NSString *mode) {
	NSString *value = mode.lowercaseString;
	return [value isEqualToString: @"verify-full"] || [value isEqualToString: @"verify-ca"] ||
		   [value isEqualToString: @"require"];
}
@end
