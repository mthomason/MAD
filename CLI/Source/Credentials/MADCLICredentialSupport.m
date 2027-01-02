//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLICredentialSupport.m
//  mad
//

#import "MADCLICredentialSupport.h"
#import "MADCLIGenerations.h"
#import "MADCLIKit.h"

#import <MAD/MADQLError.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADStoreObject.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqStoreContext.h>
#import <MADFoundation/MADCredentialIndex.h>
#import <MADFoundation/MADCredentialIndexStore.h>
#import <MADFoundation/MADCredentialMapProvider.h>
#import <MADFoundation/MADUnavailableCredentialProvider.h>
#import <MADFoundation/MADFileSystemPath.h>

#if __APPLE__
#import <MADFoundation/MADKeychainCredentialProvider.h>
#elif defined(_WIN32)
#import <MADFoundation/MADWindowsCredentialProvider.h>
#elif defined(__linux__) && defined(MAD_HAVE_LIBSECRET)
#import <MADFoundation/MADLinuxSecretServiceCredentialProvider.h>
#endif

@implementation MADCLICredentialRequest
@end

NSDictionary<NSNumber *, NSString *> * _Nullable
MADCLIQueryIdentifiersForMADQLSources(id<MADDocumentDataProtocol> document,
									  MADQLDocumentStoredProgram *program,
									  NSArray<RptqQuery *> * _Nullable * _Nullable outRepresentatives,
									  NSError * _Nullable * _Nullable error) {
	if (document == nil || document.storeContext == nil || program == nil) {
		if (error) *error = MADCLICredentialFailure(@"missing",
			@"The document's MADQL sources could not be read.", nil, @"bind");
		return nil;
	}
	NSMutableArray<RptqQuery *> *leaves = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSNumber *> *nameForQuery = [NSMutableDictionary dictionary];
	NSMutableSet<NSNumber *> *usedQueryIDs = [NSMutableSet set];
	NSMutableArray<NSArray *> *entries = [NSMutableArray array];
	for (NSString *nodeID in program.queryIDByNodeID) {
		NSNumber *queryID = program.queryIDByNodeID[nodeID];
		if (queryID != nil) [entries addObject: @[ queryID, nodeID ]];
	}
	[entries sortUsingComparator: ^NSComparisonResult(NSArray *a, NSArray *b) {
		NSComparisonResult byID = [(NSNumber *)a[0] compare: (NSNumber *)b[0]];
		if (byID != NSOrderedSame) return byID;
		return [(NSString *)a[1] compare: (NSString *)b[1] options: NSNumericSearch];
	}];
	NSUInteger sourceIndex = 0;
	for (MADQLDocumentSource *source in program.sources) {
		RptqQuery *representative = nil;
		for (NSArray *entry in entries) {
			NSNumber *queryID = entry[0];
			if ([usedQueryIDs containsObject: queryID]) continue;
			RptqQuery *query = (RptqQuery *)[document.storeContext objectForEntity: @"RptqQuery"
																		 identifier: queryID.longLongValue];
			if (query == nil) continue;
			if (query.inDatabase == nil || query.inDatabase.identifier != source.databaseIdentifier) continue;
			representative = query;
			[usedQueryIDs addObject: queryID];
			break;
		}
		if (representative == nil) {
			// A source used by a node that does not have its own bridge query
			// row (for example a single SELECT joining two sources) still needs
			// a stable positive identifier for credential and endpoint mapping.
			int64_t syntheticID = ((int64_t)(source.databaseIdentifier & 0x7FFFFFFFLL) << 32) |
				(int64_t)(sourceIndex + 1);
			while ([usedQueryIDs containsObject: @(syntheticID)]) syntheticID += 1;
			MADStoreObject *row = [MADStoreObject objectWithEntity: @"RptqQuery" identifier: syntheticID];
			[row setAttributeValue: source.logicalName forName: @"name"];
			[row setReference: @(source.databaseIdentifier) forName: @"inDatabase"];
			representative = [RptqQuery objectWithBackingObject: row storeContext: document.storeContext];
			[usedQueryIDs addObject: @(syntheticID)];
		}
		[leaves addObject: representative];
		nameForQuery[@(representative.identifier)] = source.logicalName;
		sourceIndex++;
	}
	if (outRepresentatives != NULL) *outRepresentatives = leaves;
	return nameForQuery;
}

static NSError *MADCLICredentialError(NSString *reason, NSString *message, NSString *sourceName, NSString *phase);

#if !defined(_WIN32)
#import <termios.h>
#import <unistd.h>
#else
#include <io.h>
#endif

NSError *MADCLICredentialFailure(NSString *reason, NSString *message, NSString *sourceName, NSString *phase) {
	return MADCLICredentialError(reason, message, sourceName, phase);
}

static NSError *MADCLICredentialError(NSString *reason, NSString *message, NSString *sourceName, NSString *phase) {
	NSError *error = MADQLErrorMake(MADQLErrorCredential, @"E_CREDENTIAL", message,
									phase ?: @"credential", sourceName, nil);
	NSMutableDictionary *userInfo = [error.userInfo mutableCopy];
	userInfo[MADQLReasonErrorKey] = reason;
	return [NSError errorWithDomain: error.domain code: error.code userInfo: userInfo];
}

static NSError *MADCLICredentialUsage(NSString *message) {
	return MADQLErrorMake(MADQLErrorInput, @"E_USAGE", message, @"credential", nil, nil);
}

NSString *MADCLICanonicalExistingPath(NSString *path) {
	if (path.length == 0) return path;
	NSURL *url = [NSURL fileURLWithPath: [path stringByStandardizingPath]];
	return url.URLByResolvingSymlinksInPath.path ?: url.path;
}

static NSError *MADCLITransportError(NSString *code, NSString *message) {
	MADQLErrorCode errorCode = [code isEqualToString: @"E_UNSUPPORTED"] ? MADQLErrorUnsupported : MADQLErrorInput;
	return MADQLErrorMake(errorCode, code, message, @"bind", nil, nil);
}

BOOL MADCLIApplyTransportOverrides(MADCLIContext *context,
								   NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *sources,
								   NSArray<NSString *> *names,
								   NSError **error) {
	BOOL hasMode = [context.options hasOptionNamed: @"transport"];
	BOOL hasServerName = [context.options hasOptionNamed: @"server-name"];
	BOOL hasTrust = [context.options hasOptionNamed: @"trust"];
	BOOL hasCA = [context.options hasOptionNamed: @"ca"];
	if (!hasMode && !hasServerName && !hasTrust && !hasCA) return YES;

	NSString *mode = hasMode ? [[context.options stringForOptionNamed: @"transport"] lowercaseString] : nil;
	NSSet<NSString *> *modes = [NSSet setWithArray: @[ @"verify-full", @"verify-ca", @"require",
													   @"prefer", @"allow", @"disable" ]];
	if (hasMode && ![modes containsObject: mode ?: @""]) {
		if (error) *error = MADCLITransportError(@"E_USAGE",
			@"--transport accepts verify-full, verify-ca, require, prefer, allow or disable.");
		return NO;
	}
	NSString *serverName = hasServerName ? [context.options stringForOptionNamed: @"server-name"] : nil;
	serverName = [serverName stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (hasServerName && serverName.length == 0) {
		if (error) *error = MADCLITransportError(@"E_USAGE", @"--server-name needs a name.");
		return NO;
	}
	NSString *trust = hasTrust ? [[context.options stringForOptionNamed: @"trust"] lowercaseString] : nil;
	if (hasTrust && ![trust isEqualToString: MADEndpointTrustPolicySystem]) {
		if (error) *error = MADCLITransportError(@"E_UNSUPPORTED",
			[NSString stringWithFormat: @"This build enforces only the '%@' trust policy.", MADEndpointTrustPolicySystem]);
		return NO;
	}
	NSString *caPath = hasCA ? [context resolvePath: [context.options stringForOptionNamed: @"ca"]] : nil;
	if (hasCA) {
		BOOL directory = NO;
		if (caPath.length == 0 || !MADFileSystemPathExists(caPath, &directory) || directory) {
			if (error) *error = MADCLITransportError(@"E_USAGE", @"--ca needs the path to an existing certificate file.");
			return NO;
		}
	}

	NSArray<NSString *> *targets = names ?: sources.allKeys;
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *replacements = [NSMutableDictionary dictionary];
	for (NSString *name in targets) {
		MADQLSourceDescriptor *source = sources[name];
		if (source == nil) continue;
		if (source.isSQLite) {
			if (error) *error = MADCLITransportError(@"E_USAGE",
				@"Transport options apply to server sources, not SQLite files.");
			return NO;
		}
		replacements[name] = [[MADQLSourceDescriptor alloc] initWithLogicalName: source.logicalName
																  driverToken: source.driverToken
																		 host: source.host
																		 port: source.port
																	 database: source.database
																	 instance: source.instance
																	 filePath: source.filePath
																transportMode: mode ?: source.transportMode
																   serverName: serverName.length > 0 ? serverName : source.transportServerName
																  trustPolicy: MADEndpointTrustPolicySystem
																	   caPath: caPath ?: source.transportCAPath];
	}
	[sources addEntriesFromDictionary: replacements];
	return YES;
}

MADEndpointDescriptor *MADCLIEndpointForSource(MADQLSourceDescriptor *source, NSError **error) {
	// SQLite is a local file: plaintext transport, no server name.  A network
	// source records the transport policy this build asks the driver for; the
	// capability contract states that certificate verification is not yet
	// enforced by every driver.
	BOOL sqlite = source.isSQLite;
	NSString *transport = sqlite ? MADEndpointTransportModePlaintext : source.transportMode;
	NSString *serverName = sqlite ? @"" : (source.transportServerName ?: source.host ?: @"");
	NSString *trust = sqlite ? MADEndpointTrustPolicySystem : (source.transportTrustPolicy ?: MADEndpointTrustPolicySystem);
	if (!sqlite && ![trust isEqualToString: MADEndpointTrustPolicySystem]) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   [NSString stringWithFormat: @"This build enforces only the '%@' trust policy.", MADEndpointTrustPolicySystem],
										   @"bind", source.logicalName, nil);
		return nil;
	}
	// A named CA bundle is part of the endpoint identity by content, not by
	// path: the binding authorizes exactly these trust anchors, and a later
	// file at the same path with other bytes does not satisfy it.  The digest
	// is the descriptor's cached value, so the connection later carries the
	// exact content this identity authorized.
	NSString *trustAnchor = nil;
	if (!sqlite && source.transportCAPath.length > 0) {
		trustAnchor = source.transportCAAnchorSha256;
		if (trustAnchor == nil) {
			if (error) *error = MADCLICredentialError(@"unsafe_trust",
				[NSString stringWithFormat: @"The source '%@' names a CA bundle that cannot be read.", source.logicalName],
				source.logicalName, @"bind");
			return nil;
		}
	}
	return [MADEndpointDescriptor descriptorWithDriver: source.driverToken
												  host: source.host
												  port: source.port
											  database: source.database
											  instance: source.instance
											sqlitePath: source.filePath
												  auth: source.requiresCredentials ? @"password" : @"none"
										 transportMode: transport
											serverName: serverName
										   trustPolicy: trust
								 trustAnchorSha256: trustAnchor
												 error: error];
}

id<MADCredentialProvider> MADCLINativeUserCredentialProvider(void) {
#if __APPLE__
	return [[MADKeychainCredentialProvider alloc] init];
#elif defined(_WIN32)
	return [[MADWindowsCredentialProvider alloc] init];
#elif defined(__linux__) && defined(MAD_HAVE_LIBSECRET)
	return [[MADLinuxSecretServiceCredentialProvider alloc] init];
#else
	return [[MADUnavailableCredentialProvider alloc] init];
#endif
}

id<MADCredentialProvider> MADCLICredentialProviderForIndex(MADCredentialIndex *index,
														   NSString *mapPath,
														   NSString *credentialDirectory,
														   NSError **error) {
	if (mapPath.length > 0) {
		NSString *directory = credentialDirectory;
		if (directory.length == 0) directory = [MADCredentialMapProvider systemdCredentialsDirectory];
		if (directory.length == 0) {
			if (error) *error = MADCLICredentialError(@"input_required",
				@"A service credential map needs --credential-dir (or a systemd CREDENTIALS_DIRECTORY).",
				nil, @"credential");
			return nil;
		}
		return [[MADCredentialMapProvider alloc] initWithIndex: index credentialDirectory: directory];
	}
	return MADCLINativeUserCredentialProvider();
}

MADCredentialIndexStore *MADCLICredentialIndexStoreForMapPath(NSString *mapPath, NSError **error) {
	NSURL *url = nil;
	if (mapPath.length > 0) {
		url = [NSURL fileURLWithPath: [mapPath stringByStandardizingPath]];
	} else {
		url = [MADCredentialIndexStore defaultIndexURL];
	}
	if (url == nil) {
		if (error) *error = MADCLICredentialError(@"unsafe_store", @"No credential index location is available.", nil, @"credential");
		return nil;
	}
	return [[MADCredentialIndexStore alloc] initWithIndexURL: url];
}

static id<MADCredentialProvider> MADCLINativeProvider(MADCredentialIndex *index,
													  MADCLICredentialRequest *request,
													  NSError **error) {
	return MADCLICredentialProviderForIndex(index, request.credentialMapPath, request.credentialDirectory, error);
}

static MADCredentialIndexStore *MADCLIIndexStoreForRequest(MADCLICredentialRequest *request, NSError **error) {
	return MADCLICredentialIndexStoreForMapPath(request.credentialMapPath, error);
}

static id MADCLISourceKeyForRequest(MADCLICredentialRequest *request, NSString *sourceName, NSError **error) {
	if (request.kind == MADCLICredentialContextKindSourcesFile) return sourceName;
	NSNumber *identifier = request.queryIdentifiers[sourceName];
	if (identifier == nil || identifier.integerValue <= 0) {
		if (error) *error = MADCLICredentialError(@"missing",
			[NSString stringWithFormat: @"The document has no leaf identifier for '%@'.", sourceName],
			sourceName, @"bind");
		return nil;
	}
	return identifier;
}

static NSDictionary<NSString *, MADCredential *> *MADCLIResolveFromIndex(MADCLICredentialRequest *request,
																		 NSError **error) {
	NSError *storeError = nil;
	MADCredentialIndexStore *store = MADCLIIndexStoreForRequest(request, &storeError);
	if (store == nil) { if (error) *error = storeError; return nil; }
	MADCredentialIndex *index = [store loadIndexWithError: &storeError];
	if (index == nil) {
		if (error) *error = storeError ?: MADCLICredentialError(@"store_denied",
			@"The credential index could not be read.", nil, @"credential");
		return nil;
	}
	id<MADCredentialProvider> provider = MADCLINativeProvider(index, request, &storeError);
	if (provider == nil) { if (error) *error = storeError; return nil; }
	if (!provider.isAvailable) {
		if (error) *error = MADCLICredentialError(provider.unavailableReason ?: @"provider_unavailable",
			[NSString stringWithFormat: @"This build has no usable credential store (%@).", provider.providerName],
			nil, @"credential");
		return nil;
	}

	MADCredentialBindingKind kind = request.kind == MADCLICredentialContextKindDocument
		? MADCredentialBindingKindDocument : MADCredentialBindingKindSources;
	NSMutableDictionary<NSString *, MADCredential *> *credentials = [NSMutableDictionary dictionary];

	for (NSString *sourceName in [request.sources.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
		MADQLSourceDescriptor *source = request.sources[sourceName];
		// A CA named by the source is compared through the endpoint identity, not
		// trusted because it is present: the binding authorizes exactly the CA
		// content it was written with, and any other anchor is endpoint_mismatch.
		NSError *endpointError = nil;
		MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, &endpointError);
		if (endpoint == nil) {
			if (error) *error = endpointError;
			return nil;
		}
		id sourceKey = MADCLISourceKeyForRequest(request, sourceName, &storeError);
		if (sourceKey == nil) { if (error) *error = storeError; return nil; }

		MADCredentialBinding *binding = [index bindingForKind: kind
												canonicalPath: request.canonicalPath
													sourceKey: sourceKey];
		if (binding == nil) {
			if (error) *error = MADCLICredentialError(@"missing",
				[NSString stringWithFormat: @"The source '%@' has no credential binding. Run 'mad credentials add'.", sourceName],
				sourceName, @"bind");
			return nil;
		}
		if (![endpoint isEqualToEndpoint: binding.expectedEndpoint]) {
			if (error) *error = MADCLICredentialError(@"endpoint_mismatch",
				[NSString stringWithFormat: @"The source '%@' no longer matches its saved binding.", sourceName],
				sourceName, @"bind");
			return nil;
		}
		MADCredentialProfile *profile = [index profileForIdentifier: binding.profileId];
		if (profile == nil) {
			if (error) *error = MADCLICredentialError(@"missing",
				[NSString stringWithFormat: @"The profile for '%@' is missing from the index.", sourceName],
				sourceName, @"bind");
			return nil;
		}
		if (!profile.isEnabled) {
			if (error) *error = MADCLICredentialError(@"disabled",
				[NSString stringWithFormat: @"The profile '%@' is disabled.", profile.label],
				sourceName, @"credential");
			return nil;
		}
		if (![endpoint isEqualToEndpoint: profile.endpoint]) {
			if (error) *error = MADCLICredentialError(@"endpoint_mismatch",
				[NSString stringWithFormat: @"The profile '%@' is bound to another endpoint.", profile.label],
				sourceName, @"credential");
			return nil;
		}
		NSError *providerError = nil;
		MADCLITestTraceEvent(@"secret-acquire", sourceName);
		MADCredentialSecret *secret = [provider secretForProfile: profile error: &providerError];
		if (secret == nil) {
			if (error) *error = providerError ?: MADCLICredentialError(@"missing",
				[NSString stringWithFormat: @"The secret for '%@' is not stored.", profile.label],
				sourceName, @"credential");
			return nil;
		}
		if (![secret.profileId isEqualToString: profile.identifier] ||
			![secret.versionId isEqualToString: profile.versionId] ||
			![secret.endpointSha256 isEqualToString: endpoint.endpointSHA256]) {
			if (error) *error = MADCLICredentialError(@"invalid_envelope",
				[NSString stringWithFormat: @"The stored secret for '%@' does not match its profile.", profile.label],
				sourceName, @"credential");
			return nil;
		}
		credentials[sourceName] = [[MADCredential alloc] initWithUsername: secret.user andPassword: secret.password];
	}
	return credentials;
}

#pragma mark - One-use input

static NSData *MADCLIReadBoundedStdin(NSUInteger limit, NSError **error) {
	NSMutableData *data = [NSMutableData data];
	uint8_t buffer[4096];
	for (;;) {
		size_t count = fread(buffer, 1, sizeof(buffer), stdin);
		if (count > 0) {
			if (data.length + count > limit) {
				if (error) *error = MADCLICredentialError(@"input_required",
					@"The redirected credential input is too large.", nil, @"input");
				return nil;
			}
			[data appendBytes: buffer length: count];
		}
		if (count < sizeof(buffer)) {
			if (ferror(stdin)) {
				if (error) *error = MADCLICredentialError(@"input_required",
					@"The redirected credential input could not be read.", nil, @"input");
				return nil;
			}
			break;
		}
	}
	return data;
}

static MADCredential *MADCLICredentialFromJSONData(NSData *data, NSError **error) {
	if ([data rangeOfData: [NSData dataWithBytes: "\0" length: 1] options: 0 range: NSMakeRange(0, data.length)].location != NSNotFound) {
		if (error) *error = MADCLICredentialError(@"input_required", @"The credential input contains a NUL byte.", nil, @"input");
		return nil;
	}
	NSError *jsonError = nil;
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: &jsonError];
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLICredentialError(@"input_required", @"The credential input must be one JSON object.", nil, @"input");
		return nil;
	}
	NSDictionary *dictionary = object;
	if (dictionary.count != 2 ||
		![dictionary[@"user"] isKindOfClass: [NSString class]] ||
		![dictionary[@"password"] isKindOfClass: [NSString class]]) {
		if (error) *error = MADCLICredentialError(@"input_required",
			@"The credential JSON must contain exactly user and password.", nil, @"input");
		return nil;
	}
	NSString *user = dictionary[@"user"];
	NSString *password = dictionary[@"password"];
	if (user.length == 0 || password.length == 0) {
		if (error) *error = MADCLICredentialError(@"input_required", @"The username and password must not be empty.", nil, @"input");
		return nil;
	}
	return [[MADCredential alloc] initWithUsername: user andPassword: password];
}

static MADCredential *MADCLICredentialFromPasswordLine(NSData *data, NSString *user, NSError **error) {
	if (user.length == 0) {
		if (error) *error = MADCLICredentialError(@"input_required",
			@"--password-stdin needs --user NAME.", nil, @"input");
		return nil;
	}
	NSMutableData *bytes = [data mutableCopy];
	if (bytes.length >= 2 && ((const uint8_t *)bytes.bytes)[bytes.length - 2] == '\r' &&
		((const uint8_t *)bytes.bytes)[bytes.length - 1] == '\n') {
		[bytes setLength: bytes.length - 2];
	} else if (bytes.length >= 1 && ((const uint8_t *)bytes.bytes)[bytes.length - 1] == '\n') {
		[bytes setLength: bytes.length - 1];
	}
	const uint8_t *raw = bytes.bytes;
	for (NSUInteger i = 0; i < bytes.length; i++) {
		if (raw[i] == '\r' || raw[i] == '\n' || raw[i] == 0) {
			if (error) *error = MADCLICredentialError(@"input_required",
				@"The password input contains an embedded line break or NUL.", nil, @"input");
			return nil;
		}
	}
	NSString *password = [[NSString alloc] initWithData: bytes encoding: NSUTF8StringEncoding];
	if (password == nil || password.length == 0) {
		if (error) *error = MADCLICredentialError(@"input_required", @"The password must not be empty.", nil, @"input");
		return nil;
	}
	return [[MADCredential alloc] initWithUsername: user andPassword: password];
}

#if !defined(_WIN32)
static NSInteger MADCLIReadTTYLine(FILE *tty, char *buffer, size_t length) {
	if (fgets(buffer, (int)length, tty) == NULL) return -1;
	size_t used = strlen(buffer);
	while (used > 0 && (buffer[used - 1] == '\n' || buffer[used - 1] == '\r')) buffer[--used] = '\0';
	return (NSInteger)used;
}
#endif

/// A source name and endpoint come from a portable file, which an attacker may
/// write; a control character there could redraw the terminal lines that show
/// the destination and endpoint hash immediately before the password prompt.
static NSString *MADCLIPromptSafeText(NSString *text) {
	NSMutableString *safe = [text mutableCopy] ?: [NSMutableString string];
	NSCharacterSet *controls = [NSCharacterSet controlCharacterSet];
	for (NSUInteger i = 0; i < safe.length; i++) {
		if ([controls characterIsMember: [safe characterAtIndex: i]]) {
			[safe replaceCharactersInRange: NSMakeRange(i, 1) withString: @"?"];
		}
	}
	return safe;
}

static MADCredential *MADCLIPromptForCredential(MADQLSourceDescriptor *source,
												MADEndpointDescriptor *endpoint,
												NSString *userName,
												NSError **error) {
#if defined(_WIN32)
	if (error) *error = MADCLICredentialError(@"input_required",
		@"Interactive credential entry is not implemented in this Windows build; use --credential-map.",
		source.logicalName, @"input");
	return nil;
#else
	FILE *tty = fopen("/dev/tty", "r+");
	if (tty == NULL) {
		if (error) *error = MADCLICredentialError(@"input_required",
			@"No controlling terminal is available for --prompt.", source.logicalName, @"input");
		return nil;
	}
	NSString *destination = source.isSQLite
		? [NSString stringWithFormat: @"file %@", source.filePath]
		: [NSString stringWithFormat: @"%@@%@:%ld/%@", source.driverToken, source.host,
		   (long)source.port, source.database];
	fprintf(tty, "Source %s -> %s\n",
			MADCLIPromptSafeText(source.logicalName).UTF8String,
			MADCLIPromptSafeText(destination).UTF8String);
	fprintf(tty, "Endpoint %s\n", endpoint.endpointSHA256.UTF8String);
	fflush(tty);

	char userNameBuffer[1024] = {0};
	if (userName.length == 0) {
		fputs("Username: ", tty);
		fflush(tty);
		if (MADCLIReadTTYLine(tty, userNameBuffer, sizeof(userNameBuffer)) <= 0) {
			fclose(tty);
			if (error) *error = MADCLICredentialError(@"input_required", @"No username was entered.", source.logicalName, @"input");
			return nil;
		}
		userName = [NSString stringWithUTF8String: userNameBuffer];
	}

	struct termios original;
	BOOL changed = NO;
	if (tcgetattr(fileno(tty), &original) == 0) {
		struct termios hidden = original;
		hidden.c_lflag &= (tcflag_t)~ECHO;
		if (tcsetattr(fileno(tty), TCSAFLUSH, &hidden) == 0) changed = YES;
	}
	fputs("Password: ", tty);
	fflush(tty);
	char passwordBuffer[4096] = {0};
	NSInteger passwordLength = MADCLIReadTTYLine(tty, passwordBuffer, sizeof(passwordBuffer));
	if (changed) tcsetattr(fileno(tty), TCSAFLUSH, &original);
	fputs("\n", tty);
	fflush(tty);
	fclose(tty);

	if (passwordLength <= 0) {
		if (error) *error = MADCLICredentialError(@"input_required", @"No password was entered.", source.logicalName, @"input");
		return nil;
	}
	NSString *password = [NSString stringWithUTF8String: passwordBuffer];
	if (password.length == 0) {
		if (error) *error = MADCLICredentialError(@"input_required", @"No password was entered.", source.logicalName, @"input");
		return nil;
	}
	return [[MADCredential alloc] initWithUsername: userName andPassword: password];
#endif
}

static NSDictionary<NSString *, MADCredential *> *MADCLIResolveOneUse(MADCLICredentialRequest *request,
																	 NSError **error) {
	NSString *sourceName = request.sources.allKeys.firstObject;
	if (request.sources.count != 1) {
		if (error) *error = MADCLICredentialError(@"input_required",
			@"A one-use credential can serve exactly one password-bearing source; use a credential map or saved profile for several.",
			nil, @"credential");
		return nil;
	}
	MADQLSourceDescriptor *source = request.sources[sourceName];
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, error);
	if (endpoint == nil) return nil;

	// The endpoint digest covers the trust anchor, so --expect-endpoint pins the
	// exact CA content the password may be released to.
	if (request.expectedEndpointSha256.length > 0 &&
		![request.expectedEndpointSha256.lowercaseString isEqualToString: endpoint.endpointSHA256]) {
		if (error) *error = MADCLICredentialError(@"endpoint_mismatch",
			[NSString stringWithFormat: @"The source '%@' does not match --expect-endpoint.", sourceName],
			sourceName, @"credential");
		return nil;
	}
	if (!request.prompt && request.expectedEndpointSha256.length == 0) {
		if (error) *error = MADCLICredentialError(@"input_required",
			@"Redirected one-use credentials need --expect-endpoint SHA256.", sourceName, @"credential");
		return nil;
	}

	MADCredential *credential = nil;
	if (request.prompt) {
		credential = MADCLIPromptForCredential(source, endpoint, request.userName, error);
	} else if (request.credentialsStdin) {
		NSData *data = MADCLIReadBoundedStdin(64 * 1024, error);
		if (data != nil) credential = MADCLICredentialFromJSONData(data, error);
	} else if (request.passwordStdin) {
		NSData *data = MADCLIReadBoundedStdin(64 * 1024, error);
		if (data != nil) credential = MADCLICredentialFromPasswordLine(data, request.userName, error);
	}
	if (credential == nil) return nil;
	return @{ sourceName: credential };
}

#pragma mark - Public

BOOL MADCLIApplyAuthOptions(MADCLIContext *context, MADCLICredentialRequest *request, NSError **error) {
	NSInteger modes = 0;
	if ([context.options hasOptionNamed: @"store"]) {
		request.storeMode = [context.options stringForOptionNamed: @"store"];
		if (![request.storeMode isEqualToString: @"user"]) {
			if (error) *error = MADCLICredentialUsage(@"--store accepts only 'user'.");
			return NO;
		}
		modes++;
	}
	if ([context.options hasOptionNamed: @"credential-map"]) {
		request.credentialMapPath = [context resolvePath: [context.options stringForOptionNamed: @"credential-map"]];
		request.credentialDirectory = [context.options stringForOptionNamed: @"credential-dir"];
		if (request.credentialDirectory.length > 0) {
			request.credentialDirectory = [context resolvePath: request.credentialDirectory];
		}
		modes++;
	} else if ([context.options hasOptionNamed: @"credential-dir"]) {
		if (error) *error = MADCLICredentialUsage(@"--credential-dir needs --credential-map.");
		return NO;
	}
	if ([context.options hasOptionNamed: @"prompt"]) { request.prompt = YES; modes++; }
	if ([context.options hasOptionNamed: @"credentials-stdin"]) { request.credentialsStdin = YES; modes++; }
	if ([context.options hasOptionNamed: @"password-stdin"]) { request.passwordStdin = YES; modes++; }
	request.userName = [context.options stringForOptionNamed: @"user"];
	request.expectedEndpointSha256 = [context.options stringForOptionNamed: @"expect-endpoint"];

	if (modes > 1) {
		if (error) *error = MADCLICredentialUsage(@"Select exactly one credential mode.");
		return NO;
	}
	if (request.prompt && context.nonInteractive) {
		if (error) *error = MADCLICredentialUsage(@"--non-interactive rejects --prompt.");
		return NO;
	}
	if (request.userName.length > 0 && !request.prompt && !request.passwordStdin) {
		if (error) *error = MADCLICredentialUsage(@"--user applies to --prompt or --password-stdin.");
		return NO;
	}
	if (request.expectedEndpointSha256.length > 0 &&
		(request.storeMode.length > 0 || request.credentialMapPath.length > 0)) {
		if (error) *error = MADCLICredentialUsage(@"--expect-endpoint applies to one-use credentials.");
		return NO;
	}
	return YES;
}

NSDictionary<NSString *, MADCredential *> *MADCLIResolveSourceCredentials(MADCLIContext *context,
																		 MADCLICredentialRequest *request,
																		 NSError **error) {
	BOOL hasSelector = request.storeMode.length > 0 || request.credentialMapPath.length > 0 ||
		request.prompt || request.credentialsStdin || request.passwordStdin;
	if (request.sources.count == 0) {
		if (hasSelector) {
			if (error) *error = MADCLICredentialUsage(@"No source needs credentials, so the AUTH selector is invalid.");
			return nil;
		}
		return @{};
	}
	if (!hasSelector) {
		NSString *name = request.sources.allKeys.firstObject;
		if (error) *error = MADCLICredentialError(@"missing_selector",
			[NSString stringWithFormat: @"The source '%@' needs credentials. Supply --store user, --credential-map, --prompt, --credentials-stdin or --password-stdin.", name],
			name, @"credential");
		return nil;
	}
	if (request.storeMode.length > 0 || request.credentialMapPath.length > 0) {
		return MADCLIResolveFromIndex(request, error);
	}
	return MADCLIResolveOneUse(request, error);
}
