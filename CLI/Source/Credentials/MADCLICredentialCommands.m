//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLICredentialCommands.m
//  mad
//
//  The credentials family: status, add, list, check, remove, link, uses,
//  rotate, disable, delete and template.  The index is the only authority for
//  a binding; the provider is the only place a secret exists.  Nothing here
//  connects to a database.
//

#import "MADCLI.h"
#import "MADCLIKit.h"
#include <limits.h>
#import "MADCLICredentialSupport.h"
#import "MADCLIDocument.h"

#import <MAD/MADQLError.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>

#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>

#import <MADFoundation/MADCredentialIndex.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADFoundation/MADCredentialMapProvider.h>
#import <MADFoundation/MADCredentialIndexStore.h>
#import <MADFoundation/MADCredentialSecret.h>
#import <MADFoundation/MADEndpointDescriptor.h>
#import <MADFoundation/MADSHA256.h>

#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

#pragma mark - Target

@interface MADCLICredentialTarget : NSObject
@property (nonatomic) MADCLICredentialContextKind kind;
@property (copy, nonatomic) NSString *canonicalPath;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *sources;
@property (copy, nonatomic) NSDictionary<NSString *, NSNumber *> *queryIdentifiers;
@end

@implementation MADCLICredentialTarget

+ (nullable instancetype)targetWithContext:(MADCLIContext *)context error:(NSError **)error {
	NSString *bindingsPath = [context.options stringForOptionNamed: @"bindings"];
	if (bindingsPath.length > 0) {
		NSString *resolved = [context resolvePath: bindingsPath];
		NSData *data = MADFileSystemReadDataAtPath(resolved, NULL);
		if (data == nil && error != NULL && *error == NULL) {
			*error = MADCLICredentialFailure(@"input_required",
				[NSString stringWithFormat: @"The bindings file '%@' could not be read.", resolved], nil, @"bind");
		}
		if (data == nil) return nil;
		id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: error];
		if (![object isKindOfClass: [NSDictionary class]]) {
			if (error) *error = MADCLICredentialFailure(@"input_required", @"The bindings file is not a JSON object.", nil, @"bind");
			return nil;
		}
		NSURL *baseURL = [NSURL fileURLWithPath: resolved];
		NSMutableDictionary *sources = [NSMutableDictionary dictionary];
		for (NSString *name in object) {
			MADQLSourceDescriptor *source = [MADQLSourceDescriptor descriptorWithLogicalName: name
																				 dictionary: object[name]
																					baseURL: baseURL
																					  error: error];
			if (source == nil) return nil;
			sources[name] = source;
		}
		MADCLICredentialTarget *target = [[MADCLICredentialTarget alloc] init];
		target.kind = MADCLICredentialContextKindSourcesFile;
		target.canonicalPath = MADCLICanonicalExistingPath(resolved);
		target.sources = sources;
		target.queryIdentifiers = @{};
		return target;
	}

	if (context.operands.count != 1) {
		if (error) *error = MADCLIUsageError(@"Name either one .mad document or --bindings FILE.");
		return nil;
	}
	NSString *documentPath = [context resolvePath: context.operands.firstObject];
	MADCLIDocument *document = [MADCLIDocument documentWithURL: [NSURL fileURLWithPath: documentPath] error: error];
	if (document == nil) return nil;
	RptqDocument *model = document.document.activeDocumentModel;
	NSURL *documentURL = [NSURL fileURLWithPath: documentPath];
	if (document.document.storeContext.store.isMADQLStore) {
		NSError *readError = nil;
		MADQLDocumentStoredProgram *program =
			[MADQLDocumentPersistence readProgramFromStore: document.document.storeContext.store error: &readError];
		if (program == nil) {
			if (error) *error = readError ?: MADCLICredentialFailure(@"missing",
				@"The document's MADQL definition could not be read.", nil, @"bind");
			return nil;
		}
		NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
			[MADQLDocumentAuthoring sourceDescriptorsForModel: model
													 sources: program.sources
												 documentURL: documentURL
													   error: &readError];
		if (descriptors == nil) {
			if (error) *error = readError ?: MADCLICredentialFailure(@"missing",
				@"The document's stored MADQL sources could not be read.", nil, @"bind");
			return nil;
		}
		NSDictionary<NSString *, NSNumber *> *sourceIdentifiers =
			MADCLIQueryIdentifiersForMADQLSources(document.document, program, NULL, &readError);
		if (sourceIdentifiers == nil) {
			if (error) *error = readError ?: MADCLICredentialFailure(@"missing",
				@"The document's MADQL source identifiers could not be read.", nil, @"bind");
			return nil;
		}
		if (descriptors.count == 0) {
			if (error) *error = MADCLICredentialFailure(@"missing", @"The document has no source.", nil, @"bind");
			return nil;
		}
		NSMutableDictionary<NSString *, NSNumber *> *identifiers = [NSMutableDictionary dictionary];
		for (NSNumber *queryIdentifier in sourceIdentifiers) {
			NSString *sourceName = sourceIdentifiers[queryIdentifier];
			if (sourceName.length > 0) identifiers[sourceName] = queryIdentifier;
		}
		MADCLICredentialTarget *target = [[MADCLICredentialTarget alloc] init];
		target.kind = MADCLICredentialContextKindDocument;
		target.canonicalPath = MADCLICanonicalExistingPath(documentPath);
		target.sources = descriptors;
		target.queryIdentifiers = identifiers;
		return target;
	}
	NSMutableDictionary *sources = [NSMutableDictionary dictionary];
	NSMutableDictionary *identifiers = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		NSObject <MADConnectionsPropertiesProtocol> *stored =
			(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
		if (stored == nil) continue;
		for (RptqQuery *query in database.hasQueries) {
			if ([query isComposing]) continue;
			NSString *name = query.name.length > 0 ? query.name : documentURL.lastPathComponent.stringByDeletingPathExtension;
			if (sources[name] != nil) {
				if (error) *error = MADCLICredentialFailure(@"ambiguous_item",
					[NSString stringWithFormat: @"The document names more than one source '%@'.", name], name, @"bind");
				return nil;
			}
			MADQLSourceDescriptor *source = [self descriptorForStored: stored documentURL: documentURL name: name error: error];
			if (source == nil) return nil;
			sources[name] = source;
			identifiers[name] = @(query.identifier);
		}
	}
	if (sources.count == 0) {
		if (error) *error = MADCLICredentialFailure(@"missing", @"The document has no source.", nil, @"bind");
		return nil;
	}
	MADCLICredentialTarget *target = [[MADCLICredentialTarget alloc] init];
	target.kind = MADCLICredentialContextKindDocument;
	target.canonicalPath = MADCLICanonicalExistingPath(documentPath);
	target.sources = sources;
	target.queryIdentifiers = identifiers;
	return target;
}

+ (nullable MADQLSourceDescriptor *)descriptorForStored:(NSObject <MADConnectionsPropertiesProtocol> *)stored
										  documentURL:(NSURL *)documentURL
												 name:(NSString *)name
												error:(NSError **)error {
	if (stored.databaseType == MADDatabaseTypeSqlite3) {
		NSURL *fileURL = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials: stored documentURL: documentURL];
		if (fileURL == nil) {
			if (error) *error = MADCLICredentialFailure(@"missing",
				[NSString stringWithFormat: @"The SQLite source '%@' cannot be resolved.", name], name, @"bind");
			return nil;
		}
		return [[MADQLSourceDescriptor alloc] initWithLogicalName: name driverToken: @"sqlite3"
															host: nil port: 0 database: nil instance: nil
														filePath: fileURL.path];
	}
	NSString *token = nil;
	switch (stored.databaseType) {
		case MADDatabaseTypeMySQL:		token = @"mysql"; break;
		case MADDatabaseTypePostgres:	token = @"postgres"; break;
		case MADDatabaseTypeTDS:		token = @"sqlserver"; break;
		default:						token = @"unknown"; break;
	}
	NSInteger port = stored.port > 0 ? stored.port : [MADQLSourceDescriptor defaultPortForDriverToken: token];
	NSString *instance = [token isEqualToString: @"sqlserver"] && ![stored.server isEqualToString: stored.host] ? stored.server : nil;
	return [[MADQLSourceDescriptor alloc] initWithLogicalName: name driverToken: token
														host: stored.host port: port database: stored.database
													instance: instance filePath: nil];
}

- (nullable MADQLSourceDescriptor *)sourceForKey:(NSString *)key resolvedKey:(id *)resolvedKey error:(NSError **)error {
	if (self.kind == MADCLICredentialContextKindSourcesFile) {
		MADQLSourceDescriptor *source = self.sources[key];
		if (source == nil) {
			if (error) *error = MADCLICredentialFailure(@"missing",
				[NSString stringWithFormat: @"The bindings file has no source '%@'.", key], key, @"bind");
			return nil;
		}
		if (resolvedKey) *resolvedKey = key;
		return source;
	}
	if (key.length > 0 && [key rangeOfCharacterFromSet: [[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound) {
		NSNumber *identifier = @(key.longLongValue);
		for (NSString *name in self.queryIdentifiers) {
			if ([self.queryIdentifiers[name] isEqualToNumber: identifier]) {
				if (resolvedKey) *resolvedKey = identifier;
				return self.sources[name];
			}
		}
	}
	MADQLSourceDescriptor *source = self.sources[key];
	if (source == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing",
			[NSString stringWithFormat: @"The document has no source '%@'.", key], key, @"bind");
		return nil;
	}
	if (resolvedKey) *resolvedKey = self.queryIdentifiers[key] ?: key;
	return source;
}

- (NSArray<NSString *> *)passwordSourceNames {
	NSMutableArray *names = [NSMutableArray array];
	for (NSString *name in self.sources) if (self.sources[name].requiresCredentials) [names addObject: name];
	return [names sortedArrayUsingSelector: @selector(compare:)];
}

- (id)keyForSourceName:(NSString *)name {
	if (self.kind == MADCLICredentialContextKindSourcesFile) return name;
	return self.queryIdentifiers[name] ?: name;
}

@end

#pragma mark - Index helpers

static MADCredentialIndex *MADCLILoadIndex(MADCredentialIndexStore *store, BOOL *existed, NSError **error) {
	NSError *loadError = nil;
	MADCredentialIndex *index = [store loadIndexWithError: &loadError];
	if (index != nil) {
		if (existed) *existed = YES;
		return index;
	}
	if (loadError != nil) {
		if (error) *error = MADCLICredentialFailure(@"unsafe_store",
			[NSString stringWithFormat: @"The credential index could not be read: %@", loadError.localizedDescription],
			nil, @"credential");
		return nil;
	}
	if (existed) *existed = NO;
	return [MADCredentialIndex emptyIndexWithScope: MADCredentialIndexScopeUser];
}

static BOOL MADCLISaveIndex(MADCredentialIndexStore *store, MADCredentialIndex *index,
							NSUInteger expectedRevision, NSError **error) {
	NSError *saveError = nil;
	if (![store saveIndex: index expectedRevision: expectedRevision error: &saveError]) {
		if (error) *error = MADCLICredentialFailure(@"store_denied",
			[NSString stringWithFormat: @"The credential index could not be saved: %@", saveError.localizedDescription],
			nil, @"credential");
		return NO;
	}
	return YES;
}

static NSString *MADCLIProfileLabel(MADCredentialIndex *index, NSString *base) {
	NSString *candidate = base;
	NSUInteger suffix = 2;
	while ([index profileForLabel: candidate] != nil) {
		candidate = [NSString stringWithFormat: @"%@-%lu", base, (unsigned long)suffix++];
	}
	return candidate;
}

static NSString *MADCLINewIdentifier(void) {
	return NSUUID.UUID.UUIDString.lowercaseString;
}

/// Keeps a stable, actionable provider reason rather than collapsing every
/// write or delete failure into one generic reason.
static NSString *MADCLIProviderFailureReason(NSError *providerError, NSString *fallback) {
	id reason = providerError.userInfo[MADCredentialProviderReasonErrorKey];
	NSArray<NSString *> *stable = @[ @"no_session_bus", @"provider_absent", @"provider_unavailable",
									 @"libsecret_absent", @"store_locked", @"access_denied",
									 @"cancelled", @"timeout", @"ambiguous_item",
									 @"invalid_envelope", @"secret_too_large", @"provider_failure",
									 @"not_found", @"denied", @"interaction_not_allowed",
									 @"keychain_failure", @"windows_credential_failure",
									 @"secret_envelope_invalid" ];
	if ([reason isKindOfClass: [NSString class]] && [stable containsObject: reason]) {
		return reason;
	}
	return fallback;
}

static MADQLSourceDescriptor *MADCLUSourceFromEndpoint(MADEndpointDescriptor *endpoint, NSString *name, NSString *caPath) {
	// The endpoint's transport mode, server name and trust-anchor content are
	// part of its digest; a rotate that rebuilt them from the defaults could
	// never match a profile provisioned with anything but verify-full and the
	// platform trust store.
	return [[MADQLSourceDescriptor alloc] initWithLogicalName: name
												  driverToken: endpoint.driver
														 host: endpoint.host
														 port: endpoint.port
													 database: endpoint.database
													 instance: endpoint.instance
													 filePath: endpoint.sqlitePath
												transportMode: endpoint.transportMode
												   serverName: endpoint.serverName
												  trustPolicy: endpoint.trustPolicy
													   caPath: caPath];
}

#pragma mark - Status/list/check

static MADCLIOutcome *MADCLIStatusCommand(MADCLIContext *context, NSError **error) {
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	BOOL existed = NO;
	MADCredentialIndex *index = MADCLILoadIndex(store, &existed, error);
	if (index == nil) return nil;
	NSError *providerError = nil;
	id<MADCredentialProvider> provider = MADCLICredentialProviderForIndex(index, nil, nil, &providerError);
	NSMutableDictionary *providerObject = [NSMutableDictionary dictionary];
	if (provider != nil) {
		providerObject[@"name"] = provider.providerName;
		providerObject[@"available"] = provider.isAvailable ? @YES : @NO;
		if (provider.unavailableReason.length > 0) providerObject[@"reason"] = provider.unavailableReason;
		providerObject[@"capabilities"] = provider.capabilities ?: @{};
	} else if (providerError != nil) {
		providerObject[@"name"] = @"none";
		providerObject[@"available"] = @NO;
		providerObject[@"reason"] = @"provider_unavailable";
	}
	NSDictionary *body = @{
		@"store": @{ @"scope": @"user",
					 @"indexPath": store.indexURL.path ?: @"",
					 @"present": existed ? @YES : @NO,
					 @"revision": @(index.revision),
					 @"profiles": @(index.profiles.count),
					 @"bindings": @(index.bindings.count) },
		@"provider": providerObject,
	};
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"store user · %@ · revision %lu",
						 existed ? store.indexURL.path : @"no index yet", (unsigned long)index.revision]];
	[context writeLine: [NSString stringWithFormat: @"provider %@ · %@",
						 providerObject[@"name"], [providerObject[@"available"] boolValue] ? @"available" : providerObject[@"reason"]]];
	return [MADCLIOutcome successWithBody: body];
}

static NSDictionary *MADCLISourceStatus(MADCredentialIndex *index,
										id<MADCredentialProvider> provider,
										BOOL providerAvailable,
										NSString *providerReason,
										MADCLICredentialTarget *target,
										NSString *name,
										MADQLSourceDescriptor *source,
										NSError **providerErrorOut) {
	MADCredentialBindingKind kind = target.kind == MADCLICredentialContextKindDocument
		? MADCredentialBindingKindDocument : MADCredentialBindingKindSources;
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, NULL);
	id key = [target keyForSourceName: name];
	MADCredentialBinding *binding = [index bindingForKind: kind canonicalPath: target.canonicalPath sourceKey: key];
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"name"] = name;
	object[@"key"] = key;
	object[@"driver"] = source.driverToken;
	object[@"status"] = @"missing";
	object[@"fingerprint"] = endpoint.endpointSHA256 ?: @"";
	if (binding == nil) {
		object[@"status"] = @"missing_binding";
		return object;
	}
	MADCredentialProfile *profile = [index profileForIdentifier: binding.profileId];
	if (profile == nil) {
		object[@"status"] = @"missing_profile";
		return object;
	}
	object[@"profile"] = @{ @"id": profile.identifier, @"label": profile.label };
	object[@"profileFingerprint"] = profile.endpoint.endpointSHA256 ?: @"";
	if (![endpoint isEqualToEndpoint: binding.expectedEndpoint]) {
		object[@"status"] = @"endpoint_mismatch";
		return object;
	}
	if (!profile.isEnabled) {
		object[@"status"] = @"disabled";
		return object;
	}
	if (![endpoint isEqualToEndpoint: profile.endpoint]) {
		object[@"status"] = @"endpoint_mismatch";
		return object;
	}
	if (provider == nil) {
		// A metadata-only service map: the binding and profile are valid, but
		// this process was given no envelope directory to inspect.
		object[@"status"] = @"bound";
		object[@"secretState"] = @"unchecked";
		return object;
	}
	if (!providerAvailable) {
		object[@"status"] = @"unavailable";
		object[@"secretState"] = @"unchecked";
		object[@"reason"] = providerReason ?: @"provider_unavailable";
		return object;
	}
	NSError *existsError = nil;
	BOOL exists = [provider secretExistsForProfile: profile error: &existsError];
	if (exists) {
		object[@"status"] = @"bound";
		object[@"secretState"] = @"present";
	} else if (existsError != nil) {
		object[@"status"] = @"invalid_secret";
		object[@"secretState"] = @"invalid";
		object[@"reason"] = existsError.userInfo[MADCredentialProviderReasonErrorKey] ?: @"secret_unreadable";
		if (providerErrorOut) *providerErrorOut = existsError;
	} else {
		object[@"status"] = @"missing_secret";
	}
	return object;
}

static MADCLIOutcome *MADCLIListOrCheckCommand(MADCLIContext *context, BOOL check, NSError **error) {
	MADCLICredentialTarget *target = [MADCLICredentialTarget targetWithContext: context error: error];
	if (target == nil) return nil;
	NSString *mapPath = [context.options stringForOptionNamed: @"credential-map"];
	if (mapPath.length > 0) mapPath = [context resolvePath: mapPath];
	NSString *credentialDirectory = [context.options stringForOptionNamed: @"credential-dir"];
	if (credentialDirectory.length > 0) {
		// A directory is only meaningful with the map that names its files; the
		// live path rejects the orphan option, and an offline check must not
		// silently fall back to the native user store instead.
		if (mapPath.length == 0) {
			if (error) *error = MADCLIUsageError(@"--credential-dir needs --credential-map.");
			return nil;
		}
		credentialDirectory = [context resolvePath: credentialDirectory];
	}
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(mapPath, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	BOOL existed = NO;
	MADCredentialIndex *index = MADCLILoadIndex(store, &existed, error);
	if (index == nil) return nil;
	id<MADCredentialProvider> provider = nil;
	NSError *providerError = nil;
	BOOL metadataOnlyMap = mapPath.length > 0 && credentialDirectory.length == 0 &&
		[MADCredentialMapProvider systemdCredentialsDirectory] == nil;
	if (!metadataOnlyMap) {
		provider = MADCLICredentialProviderForIndex(index, mapPath, credentialDirectory, &providerError);
		if (provider == nil) { if (error) *error = providerError; return nil; }
	}
	NSArray<NSString *> *required = [target passwordSourceNames];
	NSMutableArray *sources = [NSMutableArray array];
	BOOL providerAvailable = provider != nil && provider.isAvailable;
	NSString *providerReason = providerAvailable ? nil : (provider.unavailableReason ?: @"provider_unavailable");
	BOOL failed = required.count > 0 && provider != nil && !providerAvailable;
	for (NSString *name in required) {
		NSError *statusError = nil;
		NSDictionary *status = MADCLISourceStatus(index, provider, providerAvailable, providerReason,
												  target, name, target.sources[name], &statusError);
		[sources addObject: status];
		if (![status[@"status"] isEqualToString: @"bound"]) failed = YES;
		if (statusError != nil) failed = YES;
	}
	NSMutableDictionary *body = [@{ @"revision": @(index.revision),
									@"scope": mapPath.length > 0 ? @"service" : @"user",
									@"sources": sources } mutableCopy];
	if (provider != nil && !providerAvailable) {
		body[@"provider"] = @{ @"status": @"unavailable",
							   @"reason": providerReason };
	}
	if (check && failed) {
		NSString *failureReason = @"missing";
		for (NSDictionary *status in sources) {
			if ([status[@"status"] isEqualToString: @"bound"]) continue;
			id reason = status[@"reason"];
			if ([reason isKindOfClass: [NSString class]] && [reason length] > 0) {
				failureReason = reason;
				break;
			}
			id state = status[@"status"];
			if ([state isKindOfClass: [NSString class]] && [state length] > 0) {
				failureReason = state;
				break;
			}
		}
		if (provider != nil && !providerAvailable && [failureReason isEqualToString: @"missing"]) {
			failureReason = providerReason;
		}
		MADCLIOutcome *outcome = [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_CREDENTIAL"
																			reason: failureReason
																		   message: @"One or more required credential bindings are not usable."
																			 phase: @"check"]];
		outcome.body = body;
		if (!context.jsonRequested) {
			for (NSDictionary *status in sources) {
				if (![status[@"status"] isEqualToString: @"bound"])
					[context writeErrorLine: [NSString stringWithFormat: @"%@: %@", status[@"name"], status[@"status"]]];
			}
		}
		return outcome;
	}
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	for (NSDictionary *status in sources) {
		[context writeLine: [NSString stringWithFormat: @"%-20s %-18s %@%@", [status[@"name"] UTF8String],
							 [status[@"status"] UTF8String],
							 status[@"profile"] ? [NSString stringWithFormat: @"%@ ", status[@"profile"][@"label"]] : @"",
							 status[@"fingerprint"]]];
	}
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLIListCommand(MADCLIContext *context, NSError **error) {
	return MADCLIListOrCheckCommand(context, NO, error);
}

static MADCLIOutcome *MADCLICheckCommand(MADCLIContext *context, NSError **error) {
	return MADCLIListOrCheckCommand(context, YES, error);
}

#pragma mark - add/remove/link/uses/rotate/disable/delete

/// The credential-administration INPUT modes are exactly the three secret
/// entries; --store here names the destination, not a source of secrets.
static BOOL MADCLIApplyInputOptions(MADCLIContext *context,
									MADCLICredentialRequest *request,
									NSError **error) {
	NSInteger modes = 0;
	if ([context.options hasOptionNamed: @"prompt"]) { request.prompt = YES; modes++; }
	if ([context.options hasOptionNamed: @"credentials-stdin"]) { request.credentialsStdin = YES; modes++; }
	if ([context.options hasOptionNamed: @"password-stdin"]) { request.passwordStdin = YES; modes++; }
	request.userName = [context.options stringForOptionNamed: @"user"];
	if (modes != 1) {
		if (error) *error = MADCLIUsageError(@"Select exactly one of --prompt, --credentials-stdin or --password-stdin.");
		return NO;
	}
	if (request.prompt && context.nonInteractive) {
		if (error) *error = MADCLIUsageError(@"--non-interactive rejects --prompt.");
		return NO;
	}
	if (request.userName.length > 0 && !request.prompt && !request.passwordStdin) {
		if (error) *error = MADCLIUsageError(@"--user applies to --prompt or --password-stdin.");
		return NO;
	}
	return YES;
}

static BOOL MADCLIReadOneUseCredential(MADCLIContext *context,
									   MADQLSourceDescriptor *source,
									   NSString *expectEndpoint,
									   NSString *userName,
									   MADCredential **outCredential,
									   NSError **error) {
	MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
	request.sources = @{ source.logicalName: source };
	request.kind = MADCLICredentialContextKindSourcesFile;
	request.canonicalPath = @"";
	request.queryIdentifiers = @{};
	if (!MADCLIApplyInputOptions(context, request, error)) return NO;
	if (userName.length > 0 && request.userName.length == 0) request.userName = userName;
	request.expectedEndpointSha256 = expectEndpoint;
	NSDictionary<NSString *, MADCredential *> *credentials = MADCLIResolveSourceCredentials(context, request, error);
	if (credentials == nil) return NO;
	*outCredential = credentials[source.logicalName];
	return *outCredential != nil;
}

static MADCLIOutcome *MADCLIAddCommand(MADCLIContext *context, NSError **error) {
	NSString *storeMode = [context.options stringForOptionNamed: @"store"];
	if (storeMode.length > 0 && ![storeMode isEqualToString: @"user"]) {
		if (error) *error = MADCLIUsageError(@"--store accepts only 'user'.");
		return nil;
	}
	// --ca is allowed: the profile records the CA's content digest as part of
	// the endpoint identity.  The same CA must be presented when the profile is
	// used, or the endpoint comparison fails closed.
	MADCLICredentialTarget *target = [MADCLICredentialTarget targetWithContext: context error: error];
	if (target == nil) return nil;
	NSString *sourceKey = [context.options stringForOptionNamed: @"source"];
	if (sourceKey.length == 0) {
		if (error) *error = MADCLIUsageError(@"credentials add needs --source KEY.");
		return nil;
	}
	id resolvedKey = nil;
	MADQLSourceDescriptor *source = [target sourceForKey: sourceKey resolvedKey: &resolvedKey error: error];
	if (source == nil) return nil;
	if (!source.requiresCredentials) {
		if (error) *error = MADCLIUsageError(@"A SQLite source needs no credential.");
		return nil;
	}
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *overridden =
		[@{ source.logicalName: source } mutableCopy];
	if (!MADCLIApplyTransportOverrides(context, overridden, @[ source.logicalName ], error)) return nil;
	source = overridden[source.logicalName];

	NSError *endpointError = nil;
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, &endpointError);
	if (endpoint == nil) { if (error) *error = endpointError; return nil; }

	// The endpoint was hashed above for the profile that will be stored.  Check
	// the operator's pin against that same value and make the one-use reader
	// confirm it recomputes the same digest, so a CA bundle that changes between
	// the two derivations cannot bind one content and pin another.
	NSString *expectedEndpoint = [context.options stringForOptionNamed: @"expect-endpoint"];
	if (expectedEndpoint.length > 0) {
		if (![expectedEndpoint.lowercaseString isEqualToString: endpoint.endpointSHA256]) {
			if (error) *error = MADCLICredentialFailure(@"endpoint_mismatch",
				[NSString stringWithFormat: @"The source '%@' does not match --expect-endpoint.", source.logicalName],
				source.logicalName, @"credential");
			return nil;
		}
		expectedEndpoint = endpoint.endpointSHA256;
	}
	MADCredential *credential = nil;
	if (!MADCLIReadOneUseCredential(context, source, expectedEndpoint,
									[context.options stringForOptionNamed: @"user"], &credential, error)) {
		return nil;
	}

	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	BOOL existed = NO;
	MADCredentialIndex *index = MADCLILoadIndex(store, &existed, error);
	if (index == nil) return nil;
	NSUInteger revision = index.revision;

	MADCredentialBindingKind kind = target.kind == MADCLICredentialContextKindDocument
		? MADCredentialBindingKindDocument : MADCredentialBindingKindSources;
	if ([index bindingForKind: kind canonicalPath: target.canonicalPath sourceKey: resolvedKey] != nil) {
		if (error) *error = MADCLICredentialFailure(@"occupied",
			[NSString stringWithFormat: @"The source '%@' already has a binding; use rotate or remove.", sourceKey],
			source.logicalName, @"bind");
		return nil;
	}

	NSString *profileId = MADCLINewIdentifier();
	NSString *versionId = MADCLINewIdentifier();
	NSString *label = [context.options stringForOptionNamed: @"label"];
	if (label.length == 0) {
		NSString *base = [sourceKey stringByReplacingOccurrencesOfString: @" " withString: @"-"];
		label = MADCLIProfileLabel(index, [NSString stringWithFormat: @"%@-%@", base, [profileId substringToIndex: 8]]);
	} else if ([index profileForLabel: label] != nil) {
		if (error) *error = MADCLICredentialFailure(@"ambiguous_item",
			[NSString stringWithFormat: @"The profile label '%@' is already in use.", label], source.logicalName, @"credential");
		return nil;
	}

	NSError *profileError = nil;
	MADCredentialProfile *profile =
		[MADCredentialProfile profileWithIdentifier: profileId label: label versionId: versionId
											enabled: YES auth: @"password" endpoint: endpoint
										  secretRef: nil error: &profileError];
	if (profile == nil) { if (error) *error = profileError; return nil; }
	NSError *bindingError = nil;
	MADCredentialBinding *binding =
		[MADCredentialBinding bindingWithKind: kind canonicalPath: target.canonicalPath
									sourceKey: resolvedKey expectedEndpoint: endpoint
									profileId: profileId definitionSha256: nil error: &bindingError];
	if (binding == nil) { if (error) *error = bindingError; return nil; }

	NSError *providerError = nil;
	id<MADCredentialProvider> provider = MADCLICredentialProviderForIndex(index, nil, nil, &providerError);
	if (provider == nil || !provider.isAvailable) {
		if (error) *error = providerError ?: MADCLICredentialFailure(provider.unavailableReason ?: @"provider_unavailable",
			@"This build has no usable credential store.", source.logicalName, @"credential");
		return nil;
	}

	NSError *secretError = nil;
	MADCredentialSecret *secret =
		[MADCredentialSecret secretWithProfileId: profileId versionId: versionId
								  endpointSha256: endpoint.endpointSHA256
											user: credential.username password: credential.password
										   error: &secretError];
	if (secret == nil) { if (error) *error = secretError; return nil; }
	NSError *storeSecretError = nil;
	if (![provider storeSecret: secret forProfile: profile error: &storeSecretError]) {
		if (error) *error = MADCLICredentialFailure(
			MADCLIProviderFailureReason(storeSecretError, @"store_denied"),
			[NSString stringWithFormat: @"The secret could not be stored: %@", storeSecretError.localizedDescription],
			source.logicalName, @"credential");
		return nil;
	}

	MADCredentialIndex *newIndex = [index indexByAddingProfile: profile error: &profileError];
	if (newIndex != nil) newIndex = [newIndex indexByLinkingBinding: binding error: &bindingError];
	if (newIndex == nil) {
		[provider deleteSecretForProfile: profile error: NULL];
		if (error) *error = profileError ?: bindingError;
		return nil;
	}
	if (!MADCLISaveIndex(store, newIndex, revision, error)) {
		[provider deleteSecretForProfile: profile error: NULL];
		return nil;
	}

	NSDictionary *body = @{ @"store": @"user",
							@"profile": @{ @"id": profileId, @"label": label, @"revision": @(newIndex.revision) },
							@"source": @{ @"key": resolvedKey, @"name": source.logicalName, @"driver": source.driverToken },
							@"fingerprint": endpoint.endpointSHA256 };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"Added profile %@ for %@ · %@",
						 label, source.logicalName, endpoint.endpointSHA256]];
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLIRemoveCommand(MADCLIContext *context, NSError **error) {
	MADCLICredentialTarget *target = [MADCLICredentialTarget targetWithContext: context error: error];
	if (target == nil) return nil;
	NSString *sourceKey = [context.options stringForOptionNamed: @"source"];
	id resolvedKey = nil;
	MADQLSourceDescriptor *source = [target sourceForKey: sourceKey resolvedKey: &resolvedKey error: error];
	if (source == nil) return nil;
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	MADCredentialIndex *index = MADCLILoadIndex(store, NULL, error);
	if (index == nil) return nil;
	MADCredentialBindingKind kind = target.kind == MADCLICredentialContextKindDocument
		? MADCredentialBindingKindDocument : MADCredentialBindingKindSources;
	MADCredentialBinding *binding = [index bindingForKind: kind canonicalPath: target.canonicalPath sourceKey: resolvedKey];
	if (binding == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing",
			[NSString stringWithFormat: @"The source '%@' has no binding.", sourceKey], source.logicalName, @"bind");
		return nil;
	}
	NSUInteger revision = index.revision;
	MADCredentialIndex *newIndex = [index indexByRemovingBindingForKey: binding.bindingKey error: error];
	if (newIndex == nil) return nil;
	if (!MADCLISaveIndex(store, newIndex, revision, error)) return nil;
	NSDictionary *body = @{ @"removed": binding.bindingKey, @"revision": @(newIndex.revision) };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"Removed the binding for %@", source.logicalName]];
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLILinkCommand(MADCLIContext *context, NSError **error) {
	MADCLICredentialTarget *target = [MADCLICredentialTarget targetWithContext: context error: error];
	if (target == nil) return nil;
	NSString *sourceKey = [context.options stringForOptionNamed: @"source"];
	NSString *profileName = [context.options stringForOptionNamed: @"profile"];
	if (sourceKey.length == 0 || profileName.length == 0) {
		if (error) *error = MADCLIUsageError(@"credentials link needs --source KEY and --profile NAME.");
		return nil;
	}
	id resolvedKey = nil;
	MADQLSourceDescriptor *source = [target sourceForKey: sourceKey resolvedKey: &resolvedKey error: error];
	if (source == nil) return nil;
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	MADCredentialIndex *index = MADCLILoadIndex(store, NULL, error);
	if (index == nil) return nil;
	MADCredentialProfile *profile = [index profileForLabel: profileName] ?: [index profileForIdentifier: profileName];
	if (profile == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing_profile",
			[NSString stringWithFormat: @"No profile is named '%@'.", profileName], source.logicalName, @"credential");
		return nil;
	}
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, error);
	if (endpoint == nil) return nil;
	if (![endpoint isEqualToEndpoint: profile.endpoint]) {
		if (error) *error = MADCLICredentialFailure(@"endpoint_mismatch",
			[NSString stringWithFormat: @"The profile '%@' is bound to another endpoint.", profile.label],
			source.logicalName, @"credential");
		return nil;
	}
	MADCredentialBindingKind kind = target.kind == MADCLICredentialContextKindDocument
		? MADCredentialBindingKindDocument : MADCredentialBindingKindSources;
	if ([index bindingForKind: kind canonicalPath: target.canonicalPath sourceKey: resolvedKey] != nil) {
		if (error) *error = MADCLICredentialFailure(@"occupied", @"The target already has a binding.", source.logicalName, @"bind");
		return nil;
	}
	NSError *bindingError = nil;
	MADCredentialBinding *binding =
		[MADCredentialBinding bindingWithKind: kind canonicalPath: target.canonicalPath
									sourceKey: resolvedKey expectedEndpoint: endpoint
									profileId: profile.identifier definitionSha256: nil error: &bindingError];
	if (binding == nil) { if (error) *error = bindingError; return nil; }
	NSUInteger revision = index.revision;
	MADCredentialIndex *newIndex = [index indexByLinkingBinding: binding error: error];
	if (newIndex == nil) return nil;
	if (!MADCLISaveIndex(store, newIndex, revision, error)) return nil;
	NSDictionary *body = @{ @"profile": @{ @"id": profile.identifier, @"label": profile.label },
							@"source": @{ @"key": resolvedKey, @"name": source.logicalName },
							@"revision": @(newIndex.revision) };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"Linked %@ to profile %@", source.logicalName, profile.label]];
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLIUsesCommand(MADCLIContext *context, NSError **error) {
	NSString *profileName = [context.options stringForOptionNamed: @"profile"];
	if (profileName.length == 0) {
		if (error) *error = MADCLIUsageError(@"credentials uses needs --profile NAME.");
		return nil;
	}
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	MADCredentialIndex *index = MADCLILoadIndex(store, NULL, error);
	if (index == nil) return nil;
	MADCredentialProfile *profile = [index profileForLabel: profileName] ?: [index profileForIdentifier: profileName];
	if (profile == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing_profile",
			[NSString stringWithFormat: @"No profile is named '%@'.", profileName], nil, @"credential");
		return nil;
	}
	NSArray<MADCredentialBinding *> *bindings = [index bindingsForProfileIdentifier: profile.identifier];
	NSMutableArray *list = [NSMutableArray array];
	for (MADCredentialBinding *binding in bindings) {
		[list addObject: @{ @"kind": MADCredentialBindingKindString(binding.kind),
							@"path": binding.canonicalPath,
							@"source": binding.sourceKey,
							@"fingerprint": binding.expectedEndpoint.endpointSHA256 }];
	}
	NSDictionary *body = @{ @"profile": @{ @"id": profile.identifier, @"label": profile.label,
										   @"enabled": profile.isEnabled ? @YES : @NO },
							@"revision": @(index.revision),
							@"bindings": list };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"%@ · revision %lu · %lu use%@",
						 profile.label, (unsigned long)index.revision, (unsigned long)list.count,
						 list.count == 1 ? @"" : @"s"]];
	for (NSDictionary *binding in list) {
		[context writeLine: [NSString stringWithFormat: @"  %@ %@ · source %@",
							 binding[@"kind"], binding[@"path"], binding[@"source"]]];
	}
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLIRotateCommand(MADCLIContext *context, NSError **error) {
	NSString *profileName = [context.options stringForOptionNamed: @"profile"];
	NSNumber *revisionNumber = [context.options integerForOptionNamed: @"if-revision" minimum: 0 maximum: NSIntegerMax error: error];
	if (profileName.length == 0 || revisionNumber == nil) {
		if (error && *error == nil) *error = MADCLIUsageError(@"credentials rotate needs --profile NAME and --if-revision N.");
		return nil;
	}
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	MADCredentialIndex *index = MADCLILoadIndex(store, NULL, error);
	if (index == nil) return nil;
	if (index.revision != revisionNumber.unsignedIntegerValue) {
		if (error) *error = MADCLICredentialFailure(@"revision_conflict",
			[NSString stringWithFormat: @"The index is at revision %lu, not %lu.",
			 (unsigned long)index.revision, (unsigned long)revisionNumber.unsignedIntegerValue], nil, @"credential");
		return nil;
	}
	MADCredentialProfile *profile = [index profileForLabel: profileName] ?: [index profileForIdentifier: profileName];
	if (profile == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing_profile",
			[NSString stringWithFormat: @"No profile is named '%@'.", profileName], nil, @"credential");
		return nil;
	}
	NSError *providerError = nil;
	id<MADCredentialProvider> provider = MADCLICredentialProviderForIndex(index, nil, nil, &providerError);
	if (provider == nil || !provider.isAvailable) {
		if (error) *error = providerError ?: MADCLICredentialFailure(@"provider_unavailable",
			@"This build has no usable credential store.", nil, @"credential");
		return nil;
	}
	NSError *oldError = nil;
	MADCredentialSecret *oldSecret = [provider secretForProfile: profile error: &oldError];
	if (oldSecret == nil) {
		if (error) *error = oldError ?: MADCLICredentialFailure(@"missing", @"The current secret is not stored.", nil, @"credential");
		return nil;
	}

	// A profile bound to a CA bundle carries the anchor's content digest in its
	// endpoint identity.  Recomputing that identity needs the bundle itself.
	NSString *caPath = [context.options stringForOptionNamed: @"ca"];
	if (profile.endpoint.trustAnchorSha256.length > 0 && caPath.length == 0) {
		if (error) *error = MADCLIUsageError(
			@"This profile's endpoint identity includes a trust anchor; give --ca PATH with the same CA bundle.");
		return nil;
	}
	if (caPath.length > 0 && ![caPath isAbsolutePath]) {
		caPath = MADCLIResolveArgumentPath(caPath);
	}
	MADQLSourceDescriptor *source = MADCLUSourceFromEndpoint(profile.endpoint, profile.label, caPath);
	MADCredential *credential = nil;
	if (!MADCLIReadOneUseCredential(context, source, profile.endpoint.endpointSHA256, oldSecret.user, &credential, error)) {
		return nil;
	}
	if (![credential.username isEqualToString: oldSecret.user]) {
		if (error) *error = MADCLICredentialFailure(@"input_required",
			@"A rotation keeps the existing username; the supplied username differs.", profile.label, @"credential");
		return nil;
	}

	NSString *newVersion = MADCLINewIdentifier();
	NSError *profileError = nil;
	MADCredentialProfile *newProfile = [profile profileWithVersionId: newVersion error: &profileError];
	if (newProfile == nil) { if (error) *error = profileError; return nil; }
	NSError *secretError = nil;
	MADCredentialSecret *secret =
		[MADCredentialSecret secretWithProfileId: profile.identifier versionId: newVersion
								  endpointSha256: profile.endpoint.endpointSHA256
											user: credential.username password: credential.password
										   error: &secretError];
	if (secret == nil) { if (error) *error = secretError; return nil; }
	NSError *storeSecretError = nil;
	if (![provider storeSecret: secret forProfile: newProfile error: &storeSecretError]) {
		if (error) *error = MADCLICredentialFailure(
			MADCLIProviderFailureReason(storeSecretError, @"store_denied"),
			[NSString stringWithFormat: @"The new secret could not be stored: %@", storeSecretError.localizedDescription],
			profile.label, @"credential");
		return nil;
	}
	MADCredentialIndex *newIndex = [index indexByRotatingProfileWithIdentifier: profile.identifier
																	 versionId: newVersion error: error];
	if (newIndex == nil) return nil;
	if (!MADCLISaveIndex(store, newIndex, index.revision, error)) return nil;
	BOOL previousRemoved = NO;
	if (provider.isAvailable) {
		previousRemoved = [provider deleteSecretForProfile: profile error: NULL];
	}
	NSDictionary *body = @{ @"profile": @{ @"id": profile.identifier, @"label": profile.label,
										   @"version": newVersion },
							@"revision": @(newIndex.revision),
							@"previousSecretRemoved": @(previousRemoved) };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"Rotated %@ · revision %lu", profile.label, (unsigned long)newIndex.revision]];
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLISetEnabledCommand(MADCLIContext *context, BOOL enabled, NSError **error) {
	NSString *profileName = [context.options stringForOptionNamed: @"profile"];
	NSNumber *revisionNumber = [context.options integerForOptionNamed: @"if-revision" minimum: 0 maximum: NSIntegerMax error: error];
	if (profileName.length == 0 || revisionNumber == nil) {
		if (error && *error == nil) *error = MADCLIUsageError(@"This command needs --profile NAME and --if-revision N.");
		return nil;
	}
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	MADCredentialIndex *index = MADCLILoadIndex(store, NULL, error);
	if (index == nil) return nil;
	if (index.revision != revisionNumber.unsignedIntegerValue) {
		if (error) *error = MADCLICredentialFailure(@"revision_conflict",
			[NSString stringWithFormat: @"The index is at revision %lu, not %lu.",
			 (unsigned long)index.revision, (unsigned long)revisionNumber.unsignedIntegerValue], nil, @"credential");
		return nil;
	}
	MADCredentialProfile *profile = [index profileForLabel: profileName] ?: [index profileForIdentifier: profileName];
	if (profile == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing_profile",
			[NSString stringWithFormat: @"No profile is named '%@'.", profileName], nil, @"credential");
		return nil;
	}
	MADCredentialIndex *newIndex = [index indexBySettingProfileWithIdentifier: profile.identifier
																	  enabled: enabled error: error];
	if (newIndex == nil) return nil;
	if (!MADCLISaveIndex(store, newIndex, index.revision, error)) return nil;
	NSDictionary *body = @{ @"profile": @{ @"id": profile.identifier, @"label": profile.label,
										   @"enabled": enabled ? @YES : @NO },
							@"revision": @(newIndex.revision) };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"%@ %@ · revision %lu", enabled ? @"Enabled" : @"Disabled",
						 profile.label, (unsigned long)newIndex.revision]];
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLIDisableCommand(MADCLIContext *context, NSError **error) {
	return MADCLISetEnabledCommand(context, NO, error);
}

static MADCLIOutcome *MADCLIEnableCommand(MADCLIContext *context, NSError **error) {
	return MADCLISetEnabledCommand(context, YES, error);
}

static MADCLIOutcome *MADCLIDeleteCommand(MADCLIContext *context, NSError **error) {
	NSString *profileName = [context.options stringForOptionNamed: @"profile"];
	NSNumber *revisionNumber = [context.options integerForOptionNamed: @"if-revision" minimum: 0 maximum: NSIntegerMax error: error];
	if (profileName.length == 0 || revisionNumber == nil) {
		if (error && *error == nil) *error = MADCLIUsageError(@"credentials delete needs --profile NAME and --if-revision N.");
		return nil;
	}
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLICredentialIndexStoreForMapPath(nil, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	MADCredentialIndex *index = MADCLILoadIndex(store, NULL, error);
	if (index == nil) return nil;
	if (index.revision != revisionNumber.unsignedIntegerValue) {
		if (error) *error = MADCLICredentialFailure(@"revision_conflict",
			[NSString stringWithFormat: @"The index is at revision %lu, not %lu.",
			 (unsigned long)index.revision, (unsigned long)revisionNumber.unsignedIntegerValue], nil, @"credential");
		return nil;
	}
	MADCredentialProfile *profile = [index profileForLabel: profileName] ?: [index profileForIdentifier: profileName];
	if (profile == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing_profile",
			[NSString stringWithFormat: @"No profile is named '%@'.", profileName], nil, @"credential");
		return nil;
	}
	if ([index bindingsForProfileIdentifier: profile.identifier].count > 0) {
		if (error) *error = MADCLICredentialFailure(@"ambiguous_item",
			@"Remove every binding before deleting a profile.", profile.label, @"credential");
		return nil;
	}
	NSError *providerError = nil;
	id<MADCredentialProvider> provider = MADCLICredentialProviderForIndex(index, nil, nil, &providerError);
	if (provider == nil) {
		if (error) *error = providerError ?: MADCLICredentialFailure(@"provider_unavailable",
			@"No credential provider is available to delete the stored secret.", profile.label, @"credential");
		return nil;
	}
	if (!provider.isAvailable) {
		if (error) *error = MADCLICredentialFailure(provider.unavailableReason ?: @"provider_unavailable",
			@"The stored secret cannot be deleted while the credential provider is unavailable.",
			profile.label, @"credential");
		return nil;
	}
	NSError *deleteSecretError = nil;
	if (![provider deleteSecretForProfile: profile error: &deleteSecretError]) {
		if (error) *error = MADCLICredentialFailure(
			MADCLIProviderFailureReason(deleteSecretError, @"delete_failed"),
			[NSString stringWithFormat: @"The stored secret could not be deleted: %@",
			 deleteSecretError.localizedDescription ?: @"unknown error"],
			profile.label, @"credential");
		return nil;
	}
	MADCredentialIndex *newIndex = [index indexByDeletingProfileWithIdentifier: profile.identifier error: error];
	if (newIndex == nil) return nil;
	if (!MADCLISaveIndex(store, newIndex, index.revision, error)) return nil;
	NSDictionary *body = @{ @"deleted": profile.label, @"revision": @(newIndex.revision) };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"Deleted %@", profile.label]];
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLITemplateCommand(MADCLIContext *context, NSError **error) {
	MADCLICredentialTarget *target = [MADCLICredentialTarget targetWithContext: context error: error];
	if (target == nil) return nil;
	if ([context.options hasOptionNamed: @"transport"] ||
		[context.options hasOptionNamed: @"server-name"] ||
		[context.options hasOptionNamed: @"trust"] ||
		[context.options hasOptionNamed: @"ca"]) {
		NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *overridden = [target.sources mutableCopy];
		if (!MADCLIApplyTransportOverrides(context, overridden, nil, error)) return nil;
		target.sources = overridden;
	}
	NSString *outPath = [context.options stringForOptionNamed: @"out"];
	if (outPath.length == 0) {
		if (error) *error = MADCLIUsageError(@"credentials template needs --out PATH.");
		return nil;
	}
	NSString *resolved = [context resolvePath: outPath];
	if (MADFileSystemPathExists(resolved, NULL)) {
		if (error) *error = MADCLICredentialFailure(@"occupied",
			[NSString stringWithFormat: @"The destination '%@' already exists.", resolved], nil, @"output");
		return nil;
	}
	NSMutableArray *profiles = [NSMutableArray array];
	NSMutableArray *bindings = [NSMutableArray array];
	NSMutableArray *receipt = [NSMutableArray array];
	MADCredentialBindingKind kind = target.kind == MADCLICredentialContextKindDocument
		? MADCredentialBindingKindDocument : MADCredentialBindingKindSources;
	for (NSString *name in [target passwordSourceNames]) {
		MADQLSourceDescriptor *source = target.sources[name];
		NSError *endpointError = nil;
		MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, &endpointError);
		if (endpoint == nil) { if (error) *error = endpointError; return nil; }
		NSString *profileId = MADCLINewIdentifier();
		NSString *versionId = MADCLINewIdentifier();
		// A document's leaf name may contain a period ("MySQL.employees"); the
		// service-map secret reference accepts letters, digits, '_' and '-'.
		NSString *safe = [[name componentsSeparatedByCharactersInSet:
						   [NSCharacterSet characterSetWithCharactersInString: @" /\\:."] ] componentsJoinedByString: @"-"];
		NSString *secretRef = [MADURLFactory credentialSecretFileNameForSourceName:name];
		NSError *profileError = nil;
		MADCredentialProfile *profile =
			[MADCredentialProfile profileWithIdentifier: profileId
												  label: [NSString stringWithFormat: @"%@-service", safe]
											  versionId: versionId enabled: NO auth: @"password"
											   endpoint: endpoint secretRef: secretRef error: &profileError];
		if (profile == nil) { if (error) *error = profileError; return nil; }
		NSError *bindingError = nil;
		MADCredentialBinding *binding =
			[MADCredentialBinding bindingWithKind: kind canonicalPath: target.canonicalPath
										sourceKey: [target keyForSourceName: name]
								expectedEndpoint: endpoint profileId: profileId definitionSha256: nil
										   error: &bindingError];
		if (binding == nil) { if (error) *error = bindingError; return nil; }
		[profiles addObject: profile];
		[bindings addObject: binding];
		[receipt addObject: @{ @"source": name, @"profile": profileId, @"label": profile.label,
							   @"secretRef": secretRef, @"fingerprint": endpoint.endpointSHA256 }];
	}
	NSError *indexError = nil;
	MADCredentialIndex *index = [MADCredentialIndex indexWithScope: MADCredentialIndexScopeService
														  revision: 1
														  profiles: profiles
														  bindings: bindings error: &indexError];
	if (index == nil) { if (error) *error = indexError; return nil; }
	NSData *data = [index indexDataWithError: error];
	if (data == nil) return nil;
	if (!MADFileSystemWriteDataAtomicallyToPath(resolved, data, error)) return nil;
	MADFileSystemSetAttributesAtPath(resolved, @{ NSFilePosixPermissions: @(0600) }, NULL);
	NSDictionary *body = @{ @"path": resolved, @"revision": @1, @"profiles": receipt };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"Wrote a disabled service map with %lu profile%@ to %@",
						 (unsigned long)receipt.count, receipt.count == 1 ? @"" : @"s", resolved]];
	[context writeLine: @"Provision each secret envelope in the credential directory, review enabled, then deploy."];
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - Registration

static MADCLIOptionSpec *MADCLISourceOption(void) {
	return [MADCLIOptionSpec value: @"source" summary: @"Source name (or a document leaf id)"];
}
static MADCLIOptionSpec *MADCLIProfileOption(void) {
	return [MADCLIOptionSpec value: @"profile" summary: @"Profile label or identifier"];
}
static MADCLIOptionSpec *MADCLIRevisionOption(void) {
	return [MADCLIOptionSpec value: @"if-revision" summary: @"Require this index revision"];
}
static MADCLIOptionSpec *MADCLIStoreOption(void) {
	return [MADCLIOptionSpec value: @"store" summary: @"user -- the OS user credential store"];
}
static NSArray<MADCLIOptionSpec *> *MADCLIInputOptions(void) {
	return @[
		[MADCLIOptionSpec flag: @"prompt" summary: @"Read a username and hidden password from the terminal"],
		[MADCLIOptionSpec flag: @"credentials-stdin" summary: @"Read one JSON {user,password} from stdin"],
		[MADCLIOptionSpec flag: @"password-stdin" summary: @"Read the password from redirected stdin"],
		[MADCLIOptionSpec value: @"user" summary: @"Username for --prompt or --password-stdin"],
		[MADCLIOptionSpec value: @"expect-endpoint" summary: @"Required SHA-256 endpoint for redirected one-use input"],
		[MADCLIOptionSpec value: @"label" summary: @"Profile label"],
	];
}
static MADCLIOptionSpec *MADCLIBindingsOption(void) {
	return [MADCLIOptionSpec value: @"bindings" summary: @"Bindings file (non-secret source endpoints)"];
}

void MADCLIRegisterCredentialCommands(MADCLICommandRegistry *registry) {
	MADCLICommandSpec *spec = nil;

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials status"; spec.group = @"Credentials"; spec.summary = @"Report the credential store without unlocking";
	spec.summaryId = @"cli.command.credentials.status.summary"; spec.effect = @"local";
	spec.maximumOperands = 0; spec.function = MADCLIStatusCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials add"; spec.group = @"Credentials"; spec.summary = @"Create one native profile and exact binding";
	spec.summaryId = @"cli.command.credentials.add.summary"; spec.effect = @"secret";
	spec.usage = @"(DOC|--bindings FILE) --source KEY INPUT";
	spec.operandNames = @[ @"DOC" ]; spec.maximumOperands = 1;
	NSMutableArray *addOptions = [NSMutableArray arrayWithObject: MADCLIBindingsOption()];
	[addOptions addObject: MADCLISourceOption()];
	[addOptions addObject: MADCLIStoreOption()];
	[addOptions addObjectsFromArray: MADCLIInputOptions()];
	[addOptions addObject: [MADCLIOptionSpec value: @"transport" summary: @"TLS policy to bind: verify-full, verify-ca, require, prefer, allow or disable"]];
	[addOptions addObject: [MADCLIOptionSpec value: @"server-name" summary: @"The server name the certificate must match"]];
	[addOptions addObject: [MADCLIOptionSpec value: @"trust" summary: @"The certificate trust policy (system)"]];
	[addOptions addObject: [MADCLIOptionSpec value: @"ca" summary: @"A CA bundle file to trust"]];
	spec.options = addOptions; spec.requiredOptions = @[ @"source" ];
	spec.function = MADCLIAddCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials list"; spec.group = @"Credentials"; spec.summary = @"List redacted binding status";
	spec.summaryId = @"cli.command.credentials.list.summary"; spec.effect = @"offline";
	spec.operandNames = @[ @"DOC" ]; spec.maximumOperands = 1;
	spec.options = @[ MADCLIBindingsOption(), [MADCLIOptionSpec value: @"credential-map" summary: @"Service credential map file"],
					  [MADCLIOptionSpec value: @"credential-dir" summary: @"Directory of service secret envelopes"] ];
	spec.function = MADCLIListCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials check"; spec.group = @"Credentials"; spec.summary = @"Preflight every required binding without connecting";
	spec.summaryId = @"cli.command.credentials.check.summary"; spec.effect = @"offline";
	spec.operandNames = @[ @"DOC" ]; spec.maximumOperands = 1;
	spec.options = @[ MADCLIBindingsOption(), [MADCLIOptionSpec value: @"credential-map" summary: @"Service credential map file"],
					  [MADCLIOptionSpec value: @"credential-dir" summary: @"Directory of service secret envelopes"] ];
	spec.function = MADCLICheckCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials remove"; spec.group = @"Credentials"; spec.summary = @"Remove one exact record";
	spec.summaryId = @"cli.command.credentials.remove.summary"; spec.effect = @"secret";
	spec.operandNames = @[ @"DOC" ]; spec.maximumOperands = 1;
	spec.options = @[ MADCLIBindingsOption(), MADCLISourceOption() ];
	spec.function = MADCLIRemoveCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials link"; spec.group = @"Credentials"; spec.summary = @"Authorize reuse at an exact matching endpoint";
	spec.summaryId = @"cli.command.credentials.link.summary"; spec.effect = @"secret";
	spec.operandNames = @[ @"DOC" ]; spec.maximumOperands = 1;
	spec.options = @[ MADCLIBindingsOption(), MADCLISourceOption(), MADCLIProfileOption() ];
	spec.function = MADCLILinkCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials uses"; spec.group = @"Credentials"; spec.summary = @"List a profile's linked contexts and revision";
	spec.summaryId = @"cli.command.credentials.uses.summary"; spec.effect = @"offline";
	spec.maximumOperands = 0; spec.options = @[ MADCLIProfileOption() ];
	spec.function = MADCLIUsesCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials rotate"; spec.group = @"Credentials"; spec.summary = @"Change a password for every linked source";
	spec.summaryId = @"cli.command.credentials.rotate.summary"; spec.effect = @"secret";
	spec.maximumOperands = 0;
	spec.options = @[ MADCLIProfileOption(), MADCLIRevisionOption(),
					  [MADCLIOptionSpec flag: @"prompt" summary: @"Read a new hidden password from the terminal"],
					  [MADCLIOptionSpec flag: @"credentials-stdin" summary: @"Read one JSON {user,password} from stdin"],
					  [MADCLIOptionSpec flag: @"password-stdin" summary: @"Read the password from redirected stdin"],
					  [MADCLIOptionSpec value: @"user" summary: @"Username for --password-stdin"],
					  [MADCLIOptionSpec value: @"ca" summary: @"CA bundle the profile's trust anchor names"] ];
	spec.function = MADCLIRotateCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials enable"; spec.group = @"Credentials"; spec.summary = @"Enable a reviewed profile";
	spec.summaryId = @"cli.command.credentials.enable.summary"; spec.effect = @"secret";
	spec.maximumOperands = 0; spec.options = @[ MADCLIProfileOption(), MADCLIRevisionOption() ];
	spec.function = MADCLIEnableCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials disable"; spec.group = @"Credentials"; spec.summary = @"Block new use of a profile";
	spec.summaryId = @"cli.command.credentials.disable.summary"; spec.effect = @"secret";
	spec.maximumOperands = 0; spec.options = @[ MADCLIProfileOption(), MADCLIRevisionOption() ];
	spec.function = MADCLIDisableCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials delete"; spec.group = @"Credentials"; spec.summary = @"Delete an unlinked profile";
	spec.summaryId = @"cli.command.credentials.delete.summary"; spec.effect = @"secret";
	spec.maximumOperands = 0; spec.options = @[ MADCLIProfileOption(), MADCLIRevisionOption() ];
	spec.function = MADCLIDeleteCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"credentials template"; spec.group = @"Credentials"; spec.summary = @"Emit a disabled service map without secrets";
	spec.summaryId = @"cli.command.credentials.template.summary"; spec.effect = @"create";
	spec.operandNames = @[ @"DOC" ]; spec.maximumOperands = 1;
	spec.options = @[ MADCLIBindingsOption(),
					  [MADCLIOptionSpec value: @"out" summary: @"Destination map file"],
					  [MADCLIOptionSpec value: @"transport" summary: @"TLS policy to bind: verify-full, verify-ca, require, prefer, allow or disable"],
					  [MADCLIOptionSpec value: @"server-name" summary: @"The server name the certificate must match"],
					  [MADCLIOptionSpec value: @"trust" summary: @"The certificate trust policy (system)"],
					  [MADCLIOptionSpec value: @"ca" summary: @"A CA bundle file to trust"] ];
	spec.requiredOptions = @[ @"out" ];
	spec.function = MADCLITemplateCommand;
	[registry registerSpec: spec];

	[registry specForPath: @"credentials remove"].requiredOptions = @[ @"source" ];
	[registry specForPath: @"credentials link"].requiredOptions = @[ @"source", @"profile" ];
	[registry specForPath: @"credentials uses"].requiredOptions = @[ @"profile" ];
	[registry specForPath: @"credentials rotate"].requiredOptions = @[ @"profile", @"if-revision" ];
	[registry specForPath: @"credentials enable"].requiredOptions = @[ @"profile", @"if-revision" ];
	[registry specForPath: @"credentials disable"].requiredOptions = @[ @"profile", @"if-revision" ];
	[registry specForPath: @"credentials delete"].requiredOptions = @[ @"profile", @"if-revision" ];
}
