//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIAuthoringCommands.m
//  mad
//
//  The one-shot authoring surface: create, madql save/emit/apply, layout
//  emit/init/check/apply/verify/kinds, and the shared selection and file
//  helpers the other authoring families use.
//

#import "MADCLIAuthoringCommands.h"
#import "MADCLIQueryCommands.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIAuthoringSources.h"
#import "MADCLISourceSnapshot.h"
#import "MADCLIConnectionSupport.h"
#import "MADCLIEditingProfile.h"
#import "MADCLILayoutInterchange.h"
#import "MADCLICredentialSupport.h"
#import "MADCLIGenerations.h"
#import "MADCLICompositionCommands.h"
#import "MADCLIDiffCommands.h"
#import "MADCLISourcesCommands.h"
#import "MADCLILabelsCommands.h"
#import <MADSqlite3/MADDataTableFast.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADURLFactory.h>
#import <MAD/MADDocumentRenderProtocol.h>

#import <MAD/MADQLError.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MAD/MADQLProgram.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLBinding.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLCheck.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADPublication.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADEndpointDescriptor.h>

#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>

#import <stdio.h>
#include <stdint.h>

#pragma mark - Shared helpers

NSArray<MADCLIOptionSpec *> *MADCLIAuthoringSelectionOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"query" summary: @"Select a query by identifier"],
		[MADCLIOptionSpec flag: @"root" summary: @"Select the document's root query"],
	];
}

MADCLIOptionSpec *MADCLIAuthoringBindingsOption(void) {
	return [MADCLIOptionSpec value: @"bindings" summary: @"A bindings file of non-secret endpoints"];
}

static NSArray<MADCLIOptionSpec *> *MADCLIAuthoringAuthOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"store" summary: @"user -- the OS user credential store"],
		[MADCLIOptionSpec value: @"credential-map" summary: @"Service credential map file"],
		[MADCLIOptionSpec value: @"credential-dir" summary: @"Directory of service secret envelopes"],
		[MADCLIOptionSpec flag: @"prompt" summary: @"Read a username and hidden password from the terminal"],
		[MADCLIOptionSpec flag: @"credentials-stdin" summary: @"Read one JSON {user,password} from stdin"],
		[MADCLIOptionSpec flag: @"password-stdin" summary: @"Read the password from redirected stdin"],
		[MADCLIOptionSpec value: @"user" summary: @"Username for --prompt or --password-stdin"],
		[MADCLIOptionSpec value: @"expect-endpoint" summary: @"Required SHA-256 endpoint for redirected one-use input"],
	];
}

static NSArray<MADCLIOptionSpec *> *MADCLIAuthoringLiveOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"timeout-ms" summary: @"Elapsed-time ceiling"],
		[MADCLIOptionSpec value: @"max-rows" summary: @"Cumulative source row ceiling"],
		[MADCLIOptionSpec value: @"max-bytes" summary: @"Cumulative received-byte ceiling"],
		[MADCLIOptionSpec value: @"max-temp-bytes" summary: @"Peak temporary-storage ceiling"],
	];
}

static NSArray<MADCLIOptionSpec *> *MADCLIAuthoringTransportOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"transport" summary: @"TLS policy: verify-full, verify-ca, require, prefer, allow or disable"],
		[MADCLIOptionSpec value: @"server-name" summary: @"The server name the certificate must match"],
		[MADCLIOptionSpec value: @"trust" summary: @"The certificate trust policy (system)"],
		[MADCLIOptionSpec value: @"ca" summary: @"A CA bundle file to trust"],
	];
}

static MADCLIOutcome *MADCLIAuthoringUsage(NSString *message) {
	return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_USAGE"
													   reason: nil
													  message: message
														phase: @"parse"]];
}

static MADCLIOutcome *MADCLIAuthoringFailure(NSError *error, NSString *fallback, NSString *phase) {
	MADCLIOutcome *outcome = [MADCLIOutcome failure: MADCLIErrorFromNSError(error, fallback)];
	MADCLICommandError *typed = outcome.error;
	if (error != nil && ([error.userInfo[@"code"] isKindOfClass: [NSString class]] ||
						 ![error.domain isEqualToString: MADQLErrorDomain])) {
		typed.code = [error.userInfo[@"code"] isKindOfClass: [NSString class]] ? error.userInfo[@"code"] : typed.code;
		typed.message = error.localizedDescription ?: typed.message;
		if ([error.userInfo[@"phase"] isKindOfClass: [NSString class]]) typed.phase = error.userInfo[@"phase"];
		if ([error.userInfo[@"reason"] isKindOfClass: [NSString class]]) typed.reason = error.userInfo[@"reason"];
		if ([error.userInfo[@"element"] isKindOfClass: [NSNumber class]]) typed.element = error.userInfo[@"element"];
		if ([error.userInfo[@"span"] isKindOfClass: [NSDictionary class]]) {
			NSNumber *start = error.userInfo[@"span"][@"startByte"];
			NSNumber *end = error.userInfo[@"span"][@"endByte"];
			if ([start isKindOfClass: [NSNumber class]] && [end isKindOfClass: [NSNumber class]]) {
				typed.span = NSMakeRange(start.unsignedIntegerValue,
										 end.unsignedIntegerValue - start.unsignedIntegerValue);
			}
		}
		if ([error.userInfo[@"diagnostics"] isKindOfClass: [NSArray class]]) {
			typed.publication = @{ @"diagnostics": error.userInfo[@"diagnostics"] };
		}
	}
	typed.phase = typed.phase.length > 0 ? typed.phase : phase;
	outcome.status = typed.exitStatus;
	return outcome;
}

MADCLIOutcome *MADCLIAuthoringFailureOutcome(NSError *error, NSString *fallback, NSString *phase) {
	return MADCLIAuthoringFailure(error, fallback, phase);
}

MADCLIOutcome *MADCLIAuthoringUsageOutcome(NSString *message) {
	return MADCLIAuthoringUsage(message);
}

static NSError *MADCLIAuthoringInputError(NSString *message, NSString *phase) {
	return MADCLIAuthoringError(@"E_INPUT", message, phase);
}

id MADCLIAuthoringOpenDocument(MADCLIContext *context, NSURL *url, MADCLIOutcome **failure) {
	NSError *error = nil;
	MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: url error: &error];
	if (document == nil) {
		if (failure) *failure = MADCLIAuthoringFailure(error ?: MADCLIAuthoringInputError(
			[NSString stringWithFormat: @"The document '%@' could not be opened.", url.path], @"open"), @"E_INPUT", @"open");
		return nil;
	}
	@try {
		if (document.storeContext == nil || [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext] == nil) {
			if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringInputError(
				@"The document has no readable store.", @"open"), @"E_INPUT", @"open");
			return nil;
		}
	} @catch (NSException *exception) {
		if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringInputError(
			[NSString stringWithFormat: @"The document store could not be read: %@", exception.reason ?: exception.name], @"open"),
			@"E_INPUT", @"open");
		return nil;
	}
	return document;
}

static NSString *MADCLIAuthoringReadPath(NSString *path, NSError **error) {
	NSData *data = nil;
	if ([path isEqualToString: @"-"]) {
		NSMutableData *buffer = [NSMutableData data];
		uint8_t chunk[4096];
		for (;;) {
			size_t count = fread(chunk, 1, sizeof(chunk), stdin);
			if (count > 0) [buffer appendBytes: chunk length: count];
			if (count < sizeof(chunk)) break;
			if (buffer.length > 64u * 1024u * 1024u) {
				if (error) *error = MADCLIAuthoringInputError(@"Standard input exceeds 64 MiB.", @"read");
				return nil;
			}
		}
		if (ferror(stdin)) {
			if (error) *error = MADCLIAuthoringInputError(@"Standard input could not be read.", @"read");
			return nil;
		}
		data = buffer;
	} else {
		data = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: path] options: 0 error: NULL];
	}
	if (data == nil) {
		if (error) *error = MADCLIAuthoringInputError(
			[NSString stringWithFormat: @"The input '%@' could not be read.", path], @"read");
		return nil;
	}
	NSString *text = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
	if (text == nil) {
		if (error) *error = MADCLIAuthoringInputError(
			[NSString stringWithFormat: @"The input '%@' is not valid UTF-8.", path], @"read");
		return nil;
	}
	return text;
}

static MADCLIOutcome *MADCLIAuthoringDiagnosticsFailure(NSArray<MADCLIEditingDiagnostic *> *diagnostics);

MADQLProgram *MADCLIAuthoringParseProgram(NSString *path, MADCLIContext *context, MADCLIOutcome **failure) {
	NSError *readError = nil;
	NSString *text = MADCLIAuthoringReadPath(path, &readError);
	if (text == nil) {
		if (failure) *failure = MADCLIAuthoringFailure(readError, @"E_INPUT", @"read");
		return nil;
	}
	MADCLIEditingDiagnostic *standalone = [MADCLIEditingProfile standaloneProgramDiagnosticForText: text];
	if (standalone != nil) {
		if (failure) *failure = MADCLIAuthoringDiagnosticsFailure(@[ standalone ]);
		return nil;
	}
	MADQLParseResult *result = MADQLParseProgram(text);
	if (!result.succeeded) {
		MADQLDiagnostic *diagnostic = result.diagnostics.firstObject;
		MADCLICommandError *error = [MADCLICommandError errorWithCode: @"E_SYNTAX"
														  reason: @"grammar"
														 message: diagnostic.message ?: @"The program could not be parsed."
														   phase: @"parse"];
		if (diagnostic.span != nil) {
			error.span = NSMakeRange(diagnostic.span.startByte,
									 diagnostic.span.endByte - diagnostic.span.startByte);
		}
		if (failure) *failure = [MADCLIOutcome failure: error];
		return nil;
	}
	return result.program;
}

MADCLIOutcome *MADCLIAuthoringWriteText(MADCLIContext *context, NSString *text, NSString *defaultName, MADCLIOutcome **failure) {
	NSString *out = [context.options stringForOptionNamed: @"out"];
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	if (out.length == 0 || [out isEqualToString: @"-"]) {
		if (context.jsonRequested) {
			if (failure) *failure = MADCLIAuthoringUsage(@"--json needs --out PATH; text cannot share stdout with the envelope.");
			return nil;
		}
		[context writeData: data];
		return [MADCLIOutcome success];
	}
	NSString *path = [context resolvePath: out];
	NSError *error = nil;
	if (!MADCLIWriteArtifact(data, [NSURL fileURLWithPath: path], NO, &error)) {
		if (failure) *failure = MADCLIAuthoringFailure(error, @"E_OUTPUT", @"output");
		return nil;
	}
	return [MADCLIOutcome successWithBody: @{ @"path": path, @"bytes": @(data.length) }];
}

RptqQuery *MADCLIAuthoringSelectQuery(MADCLIContext *context, id document, MADCLIOutcome **failure) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:
		((MADHeadlessDocument *)document).storeContext];
	BOOL hasQuery = [context.options hasOptionNamed: @"query"];
	BOOL hasRoot = [context.options hasOptionNamed: @"root"];
	if (hasQuery && hasRoot) {
		if (failure) *failure = MADCLIAuthoringUsage(@"--query and --root are mutually exclusive.");
		return nil;
	}
	if (hasQuery) {
		NSError *error = nil;
		NSNumber *identifier = [context.options integerForOptionNamed: @"query" minimum: 1
															  maximum: INT64_MAX error: &error];
		if (identifier == nil) {
			if (failure) *failure = MADCLIAuthoringUsage(error.localizedDescription ?: @"--query needs a positive integer.");
			return nil;
		}
		RptqQuery *query = (RptqQuery *)[model.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																identifier: identifier.longLongValue];
		if (query == nil) {
			if (failure) *failure = MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"The document has no query %@.", identifier], @"select"),
				@"E_INPUT", @"select");
			return nil;
		}
		return query;
	}
	if (hasRoot) {
		RptqQuery *root = model.rootQuery ?: model.defaultDatabase.defaultQuery;
		if (root == nil) {
			if (failure) *failure = MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_INPUT",
				@"The document has no root query.", @"select"), @"E_INPUT", @"select");
			return nil;
		}
		return root;
	}
	RptqQuery *query = [MADCLILayoutInterchange queryForDocument: model queryIdentifier: nil error: NULL];
	if (query == nil && failure) {
		*failure = MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_INPUT",
			@"The document has no query.", @"select"), @"E_INPUT", @"select");
	}
	return query;
}

NSArray<NSDictionary *> *MADCLIAuthoringDiagnosticObjects(NSArray *diagnostics) {
	NSMutableArray *objects = [NSMutableArray arrayWithCapacity: diagnostics.count];
	for (id diagnostic in diagnostics) {
		if ([diagnostic respondsToSelector: @selector(JSONObject)]) {
			[objects addObject: [diagnostic JSONObject]];
		}
	}
	return objects;
}

#pragma mark - Schema acquisition

/// Loads the snapshots a program needs.  Snapshot mode is offline and rejects
/// every AUTH, LIVE and TLS selector; live mode resolves all credentials before
/// opening the first connection.
NSDictionary<NSString *, MADCLISourceSnapshot *> *MADCLIAuthoringSchemasForProgram(MADCLIContext *context,
																				   MADQLProgram *program,
																				   NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
																				   NSString *canonicalPath,
																				   BOOL *liveValidation,
																				   MADCLIOutcome **failure) {
	NSArray<NSString *> *snapshotPaths = [context.options stringsForOptionNamed: @"snapshot"];
	NSMutableDictionary<NSString *, MADCLISourceSnapshot *> *schemas = [NSMutableDictionary dictionary];
	if (snapshotPaths.count > 0) {
		for (NSString *path in @[ @"store", @"credential-map", @"credential-dir", @"prompt",
								  @"credentials-stdin", @"password-stdin", @"user", @"expect-endpoint",
								  @"transport", @"server-name", @"trust", @"ca" ]) {
			if ([context.options hasOptionNamed: path]) {
				if (failure) *failure = MADCLIAuthoringUsage(@"A snapshot save is offline; omit AUTH, --live and TLS options.");
				return nil;
			}
		}
		if ([context.options hasOptionNamed: @"live"]) {
			if (failure) *failure = MADCLIAuthoringUsage(@"--live and --snapshot are mutually exclusive.");
			return nil;
		}
		for (NSString *path in snapshotPaths) {
			NSError *error = nil;
			NSString *resolved = [context resolvePath: path];
			NSData *data = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: resolved] options: 0 error: NULL];
			MADCLISourceSnapshot *snapshot = data != nil ? MADCLISnapshotFromData(data, &error) : nil;
			if (snapshot == nil) {
				if (failure) *failure = MADCLIAuthoringFailure(error ?: MADCLIAuthoringInputError(
					[NSString stringWithFormat: @"The snapshot '%@' could not be read.", path], @"snapshot"),
					@"E_INPUT", @"snapshot");
				return nil;
			}
			if (snapshot.logicalName.length == 0) {
				if (program.sources.count == 1) snapshot.logicalName = program.sources.firstObject.symbol;
			}
			if (snapshot.logicalName.length == 0) {
				if (failure) *failure = MADCLIAuthoringUsage(
					@"A snapshot needs a logicalName when the program names several sources.");
				return nil;
			}
			BOOL declared = NO;
			for (MADQLSourceDeclaration *declaration in program.sources) {
				if ([declaration.symbol isEqualToString: snapshot.logicalName]) { declared = YES; break; }
			}
			if (!declared) {
				if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_BINDING",
					[NSString stringWithFormat: @"The snapshot names '%@', which the program does not declare.",
					 snapshot.logicalName], @"snapshot"), @"E_BINDING", @"snapshot");
				return nil;
			}
			if (schemas[snapshot.logicalName] != nil) {
				if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_INPUT",
					[NSString stringWithFormat: @"More than one snapshot names '%@'.", snapshot.logicalName], @"snapshot"),
					@"E_INPUT", @"snapshot");
				return nil;
			}
			schemas[snapshot.logicalName] = snapshot;
		}
		for (MADQLSourceDeclaration *declaration in program.sources) {
			if (schemas[declaration.symbol] == nil) {
				if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_SNAPSHOT",
					[NSString stringWithFormat: @"No snapshot was supplied for '%@'.", declaration.symbol], @"snapshot"),
					@"E_SNAPSHOT", @"snapshot");
				return nil;
			}
		}
		if (liveValidation) *liveValidation = NO;
		return schemas;
	}

	// Live metadata: resolve every credential, then capture each source once.
	MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
	request.kind = MADCLICredentialContextKindSourcesFile;
	request.canonicalPath = canonicalPath ?: [NSProcessInfo processInfo].environment[@"PWD"] ?: @"/";
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *passwordSources = [NSMutableDictionary dictionary];
	for (MADQLSourceDeclaration *declaration in program.sources) {
		MADQLSourceDescriptor *descriptor = sources[declaration.symbol];
		if (descriptor != nil && descriptor.requiresCredentials) {
			passwordSources[declaration.symbol] = descriptor;
		}
	}
	request.sources = passwordSources;
	NSError *authError = nil;
	if (!MADCLIApplyAuthOptions(context, request, &authError)) {
		if (failure) *failure = MADCLIAuthoringFailure(authError, @"E_CREDENTIAL", @"bind");
		return nil;
	}
	NSMutableDictionary<NSString *, MADCredential *> *credentials = nil;
	if (passwordSources.count > 0) {
		credentials = [MADCLIResolveSourceCredentials(context, request, &authError) mutableCopy];
		if (credentials == nil) {
			if (failure) *failure = MADCLIAuthoringFailure(authError, @"E_CREDENTIAL", @"bind");
			return nil;
		}
	}
	for (MADQLSourceDeclaration *declaration in program.sources) {
		MADQLSourceDescriptor *descriptor = sources[declaration.symbol];
		if (descriptor == nil) {
			if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The source '%@' has no binding.", declaration.symbol], @"bind"),
				@"E_BINDING", @"bind");
			return nil;
		}
		NSError *captureError = nil;
		MADCLISourceSnapshot *snapshot = MADCLICaptureSnapshot(descriptor, credentials[declaration.symbol], &captureError);
		if (snapshot == nil) {
			if (failure) *failure = MADCLIAuthoringFailure(captureError, @"E_SOURCE", @"capture");
			return nil;
		}
		schemas[declaration.symbol] = snapshot;
	}
	if (liveValidation) *liveValidation = YES;
	return schemas;
}


/// Modern-program schema acquisition: the same snapshot/live policy as the
/// legacy helper, keyed by the used source logical names instead of a declared
/// SOURCE list.
NSDictionary<NSString *, MADCLISourceSnapshot *> *MADCLIAuthoringSchemasForSources(MADCLIContext *context,
																					 NSArray<NSString *> *sourceSymbols,
																					 NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
																					 NSString *canonicalPath,
																					 BOOL *liveValidation,
																					 MADCLIOutcome **failure) {
	NSArray<NSString *> *snapshotPaths = [context.options stringsForOptionNamed: @"snapshot"];
	NSMutableDictionary<NSString *, MADCLISourceSnapshot *> *schemas = [NSMutableDictionary dictionary];
	if (snapshotPaths.count > 0) {
		for (NSString *path in @[ @"store", @"credential-map", @"credential-dir", @"prompt",
								  @"credentials-stdin", @"password-stdin", @"user", @"expect-endpoint",
								  @"transport", @"server-name", @"trust", @"ca" ]) {
			if ([context.options hasOptionNamed: path]) {
				if (failure) *failure = MADCLIAuthoringUsage(@"A snapshot save is offline; omit AUTH, --live and TLS options.");
				return nil;
			}
		}
		if ([context.options hasOptionNamed: @"live"]) {
			if (failure) *failure = MADCLIAuthoringUsage(@"--live and --snapshot are mutually exclusive.");
			return nil;
		}
		for (NSString *path in snapshotPaths) {
			NSError *error = nil;
			NSString *resolved = [context resolvePath: path];
			NSData *data = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: resolved] options: 0 error: NULL];
			MADCLISourceSnapshot *snapshot = data != nil ? MADCLISnapshotFromData(data, &error) : nil;
			if (snapshot == nil) {
				if (failure) *failure = MADCLIAuthoringFailure(error ?: MADCLIAuthoringInputError(
					[NSString stringWithFormat: @"The snapshot '%@' could not be read.", path], @"snapshot"),
					@"E_INPUT", @"snapshot");
				return nil;
			}
			if (snapshot.logicalName.length == 0 && sourceSymbols.count == 1) {
				snapshot.logicalName = sourceSymbols.firstObject;
			}
			if (snapshot.logicalName.length == 0) {
				if (failure) *failure = MADCLIAuthoringUsage(
					@"A snapshot needs a logicalName when the program names several sources.");
				return nil;
			}
			if (![sourceSymbols containsObject: snapshot.logicalName]) {
				if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_BINDING",
					[NSString stringWithFormat: @"The snapshot names '%@', which the program does not reference.",
					 snapshot.logicalName], @"snapshot"), @"E_BINDING", @"snapshot");
				return nil;
			}
			if (schemas[snapshot.logicalName] != nil) {
				if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_INPUT",
					[NSString stringWithFormat: @"More than one snapshot names '%@'.", snapshot.logicalName], @"snapshot"),
					@"E_INPUT", @"snapshot");
				return nil;
			}
			schemas[snapshot.logicalName] = snapshot;
		}
		for (NSString *symbol in sourceSymbols) {
			if (schemas[symbol] == nil) {
				if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_SNAPSHOT",
					[NSString stringWithFormat: @"No snapshot was supplied for '%@'.", symbol], @"snapshot"),
					@"E_SNAPSHOT", @"snapshot");
				return nil;
			}
		}
		if (liveValidation) *liveValidation = NO;
		return schemas;
	}

	MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
	request.kind = MADCLICredentialContextKindSourcesFile;
	request.canonicalPath = canonicalPath ?: [NSProcessInfo processInfo].environment[@"PWD"] ?: @"/";
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *passwordSources = [NSMutableDictionary dictionary];
	for (NSString *symbol in sourceSymbols) {
		MADQLSourceDescriptor *descriptor = sources[symbol];
		if (descriptor != nil && descriptor.requiresCredentials) passwordSources[symbol] = descriptor;
	}
	request.sources = passwordSources;
	NSError *authError = nil;
	if (!MADCLIApplyAuthOptions(context, request, &authError)) {
		if (failure) *failure = MADCLIAuthoringFailure(authError, @"E_CREDENTIAL", @"bind");
		return nil;
	}
	NSMutableDictionary<NSString *, MADCredential *> *credentials = nil;
	if (passwordSources.count > 0) {
		credentials = [MADCLIResolveSourceCredentials(context, request, &authError) mutableCopy];
		if (credentials == nil) {
			if (failure) *failure = MADCLIAuthoringFailure(authError, @"E_CREDENTIAL", @"bind");
			return nil;
		}
	}
	for (NSString *symbol in sourceSymbols) {
		MADQLSourceDescriptor *descriptor = sources[symbol];
		if (descriptor == nil) {
			if (failure) *failure = MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The source '%@' has no binding.", symbol], @"bind"),
				@"E_BINDING", @"bind");
			return nil;
		}
		NSError *captureError = nil;
		MADCLISourceSnapshot *snapshot = MADCLICaptureSnapshot(descriptor, credentials[symbol], &captureError);
		if (snapshot == nil) {
			if (failure) *failure = MADCLIAuthoringFailure(captureError, @"E_SOURCE", @"capture");
			return nil;
		}
		schemas[symbol] = snapshot;
	}
	if (liveValidation) *liveValidation = YES;
	return schemas;
}

static NSArray<MADCLIEditingDiagnostic *> *MADCLIAuthoringValidateProgram(MADQLProgram *program,
																		 NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
																		 NSDictionary<NSString *, MADCLISourceSnapshot *> *schemas) {
	return [MADCLIEditingProfile diagnosticsForProgram: program sources: sources schemas: schemas];
}

static MADCLIOutcome *MADCLIAuthoringDiagnosticsFailure(NSArray<MADCLIEditingDiagnostic *> *diagnostics) {
	if (diagnostics.count == 0) return nil;
	MADCLIEditingDiagnostic *first = diagnostics.firstObject;
	MADCLICommandError *error = [MADCLICommandError errorWithCode: first.code ?: @"E_UNREPRESENTABLE"
													  reason: first.reason.length > 0 ? first.reason : @"not_representable"
													 message: first.message ?: @"The program cannot be stored."
													   phase: @"validate"];
	if (first.span != nil) {
		error.span = NSMakeRange(first.span.startByte, first.span.endByte - first.span.startByte);
	}
	MADCLIOutcome *outcome = [MADCLIOutcome failure: error];
	outcome.body = @{ @"diagnostics": MADCLIAuthoringDiagnosticObjects(diagnostics) };
	return outcome;
}

#pragma mark - create

static MADCLIOutcome *MADCLICreateCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"create needs NEW.");
	NSString *out = [context resolvePath: context.operands.firstObject];
	NSURL *outURL = [NSURL fileURLWithPath: out];
	if ([[NSFileManager defaultManager] fileExistsAtPath: out]) {
		return MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_CONFLICT",
			[NSString stringWithFormat: @"The destination '%@' already exists.", out], @"output"), @"E_CONFLICT", @"output");
	}
	BOOL empty = [context.options hasOptionNamed: @"empty"];
	NSString *driver = [context.options stringForOptionNamed: @"driver"];
	if (empty == (driver.length > 0)) {
		return MADCLIAuthoringUsage(@"create needs exactly one of --empty or --driver TOKEN.");
	}
	NSString *parent = outURL.URLByDeletingLastPathComponent.path;
	BOOL directory = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath: parent isDirectory: &directory] || !directory) {
		return MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_OUTPUT",
			[NSString stringWithFormat: @"The parent directory '%@' does not exist.", parent], @"output"),
			@"E_OUTPUT", @"output");
	}
	NSString *temporary = [parent stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-create-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporary];
	NSError *createError = nil;
	if (empty) {
		if ([context.options hasOptionNamed: @"file"] || [context.options hasOptionNamed: @"host"] ||
			[context.options hasOptionNamed: @"port"] || [context.options hasOptionNamed: @"database"] ||
			[context.options hasOptionNamed: @"prompt"] || [context.options hasOptionNamed: @"credentials-stdin"] ||
			[context.options hasOptionNamed: @"password-stdin"] || [context.options hasOptionNamed: @"store"] ||
			[context.options hasOptionNamed: @"credential-map"]) {
			return MADCLIAuthoringUsage(@"An empty document takes no connection or credential options.");
		}
		if ([MADHeadlessDocument createEmptyDocumentAtURL: temporaryURL error: &createError] == nil) {
			return MADCLIAuthoringFailure(createError, @"E_OUTPUT", @"create");
		}
	} else {
		NSString *token = [MADQLSourceDescriptor canonicalDriverTokenForToken: driver];
		if (token.length == 0) return MADCLIAuthoringUsage([NSString stringWithFormat: @"Unknown driver '%@'.", driver]);
		BOOL sqlite = [token isEqualToString: @"sqlite3"];
		NSString *file = [context.options stringForOptionNamed: @"file"];
		NSString *host = [context.options stringForOptionNamed: @"host"];
		NSString *database = [context.options stringForOptionNamed: @"database"];
		NSString *server = [context.options stringForOptionNamed: @"server"];
		if (sqlite && (file.length == 0 || host.length > 0 || database.length > 0)) {
			return MADCLIAuthoringUsage(@"A SQLite create needs --file PATH and no --host/--database.");
		}
		if (!sqlite && (host.length == 0 || database.length == 0 || file.length > 0)) {
			return MADCLIAuthoringUsage(@"A server create needs --host and --database.");
		}
		NSError *portError = nil;
		NSNumber *port = [context.options integerForOptionNamed: @"port" minimum: 1 maximum: 65535 error: &portError];
		if (!sqlite && port == nil) {
			return MADCLIAuthoringUsage(portError.localizedDescription ?: @"A server create needs --port.");
		}
		MADQLSourceDescriptor *source = [[MADQLSourceDescriptor alloc]
			initWithLogicalName: outURL.lastPathComponent.stringByDeletingPathExtension ?: @"source"
				   driverToken: token
						  host: sqlite ? nil : host
						  port: sqlite ? 0 : port.integerValue
					  database: sqlite ? nil : database
					  instance: [token isEqualToString: @"sqlserver"] ? server : nil
					  filePath: sqlite ? [context resolvePath: file] : nil
				   transportMode: [context.options stringForOptionNamed: @"transport"]
					 serverName: [context.options stringForOptionNamed: @"server-name"]
					trustPolicy: [context.options stringForOptionNamed: @"trust"]
						 caPath: [context.options stringForOptionNamed: @"ca"]];
		MADCredential *credential = nil;
		if (source.requiresCredentials) {
			if ([context.options hasOptionNamed: @"store"] || [context.options hasOptionNamed: @"credential-map"] ||
				[context.options hasOptionNamed: @"credential-dir"]) {
				return MADCLIAuthoringUsage(@"create takes one-use input only; persistent profiles need an existing document.");
			}
			MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
			request.kind = MADCLICredentialContextKindSourcesFile;
			request.canonicalPath = [NSProcessInfo processInfo].environment[@"PWD"] ?: @"/";
			request.sources = @{ source.logicalName: source };
			NSError *authError = nil;
			if (!MADCLIApplyAuthOptions(context, request, &authError)) {
				return MADCLIAuthoringFailure(authError, @"E_CREDENTIAL", @"bind");
			}
			credential = [MADCLIResolveSourceCredentials(context, request, &authError)[source.logicalName] copy];
			if (credential == nil) return MADCLIAuthoringFailure(authError, @"E_CREDENTIAL", @"bind");
		}
		MADDatabaseConnection *connection = MADCLIConnectionForSource(source, &createError);
		if (connection == nil) return MADCLIAuthoringFailure(createError, @"E_SOURCE", @"connect");
		MADHeadlessDocument *document = [MADHeadlessDocument createDocumentAtURL: temporaryURL
														  withDatabaseConnection: connection
																		credentials: credential
																			  error: &createError];
		if (document == nil) return MADCLIAuthoringFailure(createError, @"E_SOURCE", @"create");
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil) {
		return MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_OUTPUT",
			@"The created document could not be read back.", @"output"), @"E_OUTPUT", @"output");
	}
	if (!MADCLIWriteArtifact(bytes, outURL, YES, &createError)) {
		return MADCLIAuthoringFailure(createError, @"E_OUTPUT", @"output");
	}
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"created %@ (%lu bytes)", out, (unsigned long)bytes.length]];
	}
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": @(bytes.length),
											  @"empty": @(empty) }];
}


#pragma mark - Modern MADQL authoring helpers

static NSArray<MADQLDiagnostic *> *MADQLDiagnosticsForOutcome(NSString *code, NSString *message) {
	return @[[[MADQLDiagnostic alloc] initWithCode: code message: message ?: @"" messageId: nil span: nil arguments: nil]];
}

static MADCLIOutcome *MADCLIAuthoringModernDiagnosticsFailure(NSArray<MADQLDiagnostic *> *diagnostics) {
	if (diagnostics.count == 0) return MADCLIAuthoringUsage(@"The MADQL program is invalid.");
	MADQLDiagnostic *first = diagnostics.firstObject;
	MADCLICommandError *typed = [MADCLICommandError errorWithCode: first.code ?: @"E_SYNTAX"
														   reason: first.reason ?: @"invalid"
														  message: first.message ?: @"The MADQL program is invalid."
															phase: @"validate"];
	if (first.span != nil && first.span.startByte != NSNotFound) {
		typed.span = NSMakeRange(first.span.startByte, first.span.endByte - first.span.startByte);
	}
	MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
	NSMutableArray *objects = [NSMutableArray arrayWithCapacity: diagnostics.count];
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		NSMutableDictionary *object = [NSMutableDictionary dictionary];
		object[@"code"] = diagnostic.code ?: @"E_INVALID";
		object[@"message"] = diagnostic.message ?: @"";
		if (diagnostic.reason.length > 0) object[@"reason"] = diagnostic.reason;
		if (diagnostic.identifier.length > 0) object[@"identifier"] = diagnostic.identifier;
		if (diagnostic.span != nil && diagnostic.span.startByte != NSNotFound) {
			object[@"span"] = @{ @"startByte": @(diagnostic.span.startByte),
								 @"endByte": @(diagnostic.span.endByte) };
		}
		[objects addObject: object];
	}
	outcome.body = @{ @"diagnostics": objects };
	return outcome;
}

static MADQLStatement * _Nullable MADCLIAuthoringParseModernStatement(NSString *text, MADCLIOutcome **failure) {
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	if (!parsed.succeeded) {
		if (failure) *failure = MADCLIAuthoringModernDiagnosticsFailure(parsed.diagnostics);
		return nil;
	}
	return parsed.statement;
}

static NSDictionary<NSString *, MADQLSourceSchema *> *MADCLIAuthoringEngineSchemas(NSDictionary<NSString *, MADCLISourceSnapshot *> *snapshots,
																				   NSArray<NSString *> *sourceNames) {
	NSMutableDictionary<NSString *, MADQLSourceSchema *> *result = [NSMutableDictionary dictionary];
	for (NSString *name in sourceNames) {
		MADCLISourceSnapshot *snapshot = snapshots[name];
		if (snapshot == nil) continue;
		MADQLSourceSchema *schema = [[MADQLSourceSchema alloc] init];
		NSMutableArray<MADQLSourceSchemaTable *> *tables = [NSMutableArray array];
		for (MADCLISnapshotTable *snapshotTable in snapshot.tables) {
			MADQLSourceSchemaTable *table = [[MADQLSourceSchemaTable alloc] init];
			table.nameComponents = snapshotTable.name ?: @[];
			NSMutableArray<MADQLSourceSchemaField *> *fields = [NSMutableArray array];
			for (MADCLISnapshotField *snapshotField in snapshotTable.fields) {
				MADQLSourceSchemaField *field = [[MADQLSourceSchemaField alloc] init];
				field.name = snapshotField.name;
				field.typeName = snapshotField.typeName;
				field.nativeType = snapshotField.nativeType;
				field.width = snapshotField.width;
				field.scale = snapshotField.scale;
				field.primaryKey = snapshotField.primaryKey;
				[fields addObject: field];
			}
			table.fields = fields;
			[tables addObject: table];
		}
		schema.tables = tables;
		result[name] = schema;
	}
	return result;
}

static BOOL MADCLIAuthoringTextIsModernMADQL(NSString *text) {
	return [MADCLIEditingProfile standaloneProgramDiagnosticForText: text] != nil;
}

/// Collects the physical source logical names the structure program uses, in
/// deterministic node/input order, from a structural bind over `sources`.
static NSArray<NSString *> *MADCLIAuthoringUsedSourcesForStatement(MADQLStatement *statement,
																   NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
																   NSError **error,
																   MADCLIOutcome **failure) {
	MADQLStatementParseResult *reparse = MADQLParseStatement([MADQLCanonicalTextForStatement(statement) stringByAppendingString: @""]);
	MADQLStatement *probe = reparse.succeeded ? reparse.statement : statement;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: probe bindings: sources catalog: nil];
	NSMutableArray<MADQLDiagnostic *> *blocking = [NSMutableArray array];
	for (MADQLDiagnostic *diagnostic in bound.diagnostics) {
		if ([diagnostic.code isEqualToString: @"E_UNSUPPORTED"] &&
			[diagnostic.reason isEqualToString: @"feature_unavailable"]) continue;
		if ([diagnostic.code isEqualToString: @"E_SOURCE"] &&
			[diagnostic.reason isEqualToString: @"catalog_unavailable"]) continue;
		[blocking addObject: diagnostic];
	}
	NSMutableArray<NSString *> *used = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	NSArray<NSString *> *nodeIDs = [bound.nodesByID.allKeys sortedArrayUsingComparator: ^NSComparisonResult(NSString *a, NSString *b) {
		return [a compare: b options: NSNumericSearch];
	}];
	for (NSString *nodeID in nodeIDs) {
		MADQLBoundNode *node = bound.nodesByID[nodeID];
		if (node.isSynthetic) continue;
		for (MADQLBoundInput *input in node.inputs) {
			if (input.withName.length > 0 || input.sourceName.length == 0) continue;
			if (![seen containsObject: input.sourceName]) {
				[seen addObject: input.sourceName];
				[used addObject: input.sourceName];
			}
		}
	}
	if (blocking.count > 0) {
		if (failure) *failure = MADCLIAuthoringModernDiagnosticsFailure(blocking);
		return nil;
	}
	if (used.count == 0) {
		if (failure) *failure = MADCLIAuthoringModernDiagnosticsFailure(MADQLDiagnosticsForOutcome(@"E_BINDING",
			@"The MADQL program does not reference a bound source table."));
		return nil;
	}
	for (NSString *name in used) {
		if (sources[name] == nil) {
			if (failure) *failure = MADCLIAuthoringModernDiagnosticsFailure(MADQLDiagnosticsForOutcome(@"E_BINDING",
				[NSString stringWithFormat: @"The source '%@' has no binding.", name]));
			return nil;
		}
	}
	return used;
}

static NSDictionary<NSString *, MADQLSourceSchema *> * _Nullable MADCLIAuthoringEngineSchemasForOutcome(NSDictionary<NSString *, MADCLISourceSnapshot *> *snapshots,
																									NSArray<NSString *> *used) {
	return MADCLIAuthoringEngineSchemas(snapshots, used);
}

static MADCLIOutcome *MADCLIMadQLSaveModernCommand(MADCLIContext *context, NSString *text, NSString *out, NSURL *outURL, NSError **error) {
	MADCLIOutcome *failure = nil;
	MADQLStatement *structure = MADCLIAuthoringParseModernStatement(text, &failure);
	if (structure == nil) return failure;
	NSString *bindingsOption = [context.options stringForOptionNamed: @"bindings"];
	NSError *bindingsError = nil;
	MADCLIBindingsSet *bindings = [MADCLIBindingsSet bindingsWithPath: bindingsOption document: nil error: &bindingsError];
	if (bindings == nil) return MADCLIAuthoringFailure(bindingsError, @"E_BINDING", @"bind");
	NSArray<NSString *> *used = MADCLIAuthoringUsedSourcesForStatement(structure, bindings.sources, error, &failure);
	if (used == nil) return failure;
	BOOL liveValidation = NO;
	NSDictionary<NSString *, MADCLISourceSnapshot *> *snapshots =
		MADCLIAuthoringSchemasForSources(context, used, bindings.sources, bindings.path, &liveValidation, &failure);
	if (snapshots == nil) return failure;
	id<MADQLSourceCatalog> catalog = MADCLICatalogWithSnapshots(snapshots);
	MADQLStatementParseResult *bindingParse = MADQLParseStatement(text);
	if (!bindingParse.succeeded) return MADCLIAuthoringModernDiagnosticsFailure(bindingParse.diagnostics);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: bindingParse.statement
												   bindings: bindings.sources
													catalog: catalog];
	if (!bound.succeeded) return MADCLIAuthoringModernDiagnosticsFailure(bound.diagnostics);
	NSDictionary<NSString *, MADQLSourceSchema *> *engineSchemas = MADCLIAuthoringEngineSchemasForOutcome(snapshots, used);
	if (engineSchemas == nil) return MADCLIAuthoringModernDiagnosticsFailure(MADQLDiagnosticsForOutcome(@"E_SNAPSHOT", @"A captured source schema is unreadable."));
	NSError *buildError = nil;
	MADHeadlessDocument *document = [MADQLDocumentAuthoring createDocumentAtURL: outURL
																		program: structure
																 boundStatement: bound
																	descriptors: bindings.sources
																		schemas: engineSchemas
																		  error: &buildError];
	if (document == nil) return MADCLIAuthoringFailure(buildError, @"E_UNREPRESENTABLE", @"save");
	NSData *bytes = [NSData dataWithContentsOfURL: outURL options: 0 error: NULL];
	NSMutableArray<NSString *> *outputs = [NSMutableArray array];
	MADQLBoundNode *rootNode = bound.nodesByID[bound.rootNodeID];
	for (MADQLBoundOutput *output in rootNode.outputs) [outputs addObject: output.key];
	NSUInteger queryCount = 0;
	for (MADQLBoundNode *node in bound.nodesByID.allValues) if (!node.isSynthetic) queryCount++;
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"saved %@ (%lu bytes, %lu output%@)",
							 out, (unsigned long)bytes.length, (unsigned long)outputs.count,
							 outputs.count == 1 ? @"" : @"s"]];
	}
	return [MADCLIOutcome successWithBody: @{
		@"path": out,
		@"bytes": @(bytes.length),
		@"queries": @(queryCount),
		@"outputs": outputs,
		@"layout": @YES,
		@"liveValidation": liveValidation ? @"passed" : @"pending",
		@"madql": @YES,
	}];
}

#pragma mark - madql save

static MADCLIOutcome *MADCLIMadQLSaveCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"madql save needs PROGRAM.");
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (outOption.length == 0) return MADCLIAuthoringUsage(@"madql save needs --out NEW.");
	NSString *bindingsOption = [context.options stringForOptionNamed: @"bindings"];
	if (bindingsOption.length == 0) {
		return MADCLIAuthoringUsage(@"madql save needs --bindings FILE; the endpoints are recorded in the document.");
	}
	NSString *out = [context resolvePath: outOption];
	NSURL *outURL = [NSURL fileURLWithPath: out];
	if ([[NSFileManager defaultManager] fileExistsAtPath: out]) {
		return MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_CONFLICT",
			[NSString stringWithFormat: @"The destination '%@' already exists.", out], @"output"), @"E_CONFLICT", @"output");
	}
	NSError *readError = nil;
	NSString *text = MADCLIAuthoringReadPath(context.operands.firstObject, &readError);
	if (text == nil) return MADCLIAuthoringFailure(readError, @"E_INPUT", @"read");
	if (MADCLIAuthoringTextIsModernMADQL(text)) {
		return MADCLIMadQLSaveModernCommand(context, text, out, outURL, error);
	}
	MADCLIOutcome *failure = nil;
	MADQLParseResult *parsed = MADQLParseProgram(text);
	if (!parsed.succeeded) {
		MADQLDiagnostic *diagnostic = parsed.diagnostics.firstObject;
		MADCLICommandError *parseError = [MADCLICommandError errorWithCode: @"E_SYNTAX"
																  reason: @"grammar"
																 message: diagnostic.message ?: @"The program could not be parsed."
																   phase: @"parse"];
		if (diagnostic.span != nil) {
			parseError.span = NSMakeRange(diagnostic.span.startByte, diagnostic.span.endByte - diagnostic.span.startByte);
		}
		return [MADCLIOutcome failure: parseError];
	}
	MADQLProgram *program = parsed.program;
	NSArray<MADCLIEditingDiagnostic *> *structuralDiagnostics =
		[MADCLIEditingProfile schemaIndependentDiagnosticsForProgram: program];
	if (structuralDiagnostics.count > 0) return MADCLIAuthoringDiagnosticsFailure(structuralDiagnostics);
	NSError *bindingsError = nil;
	MADCLIBindingsSet *bindings = [MADCLIBindingsSet bindingsWithPath: bindingsOption document: nil error: &bindingsError];
	if (bindings == nil) return MADCLIAuthoringFailure(bindingsError, @"E_BINDING", @"bind");
	for (MADQLSourceDeclaration *declaration in program.sources) {
		if (bindings.sources[declaration.symbol] == nil) {
			return MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The source '%@' has no binding in %@.", declaration.symbol, bindingsOption],
				@"bind"), @"E_BINDING", @"bind");
		}
	}
	BOOL liveValidation = NO;
	NSDictionary<NSString *, MADCLISourceSnapshot *> *schemas =
		MADCLIAuthoringSchemasForProgram(context, program, bindings.sources, bindings.path,
										 &liveValidation, &failure);
	if (schemas == nil) return failure;
	NSArray<MADCLIEditingDiagnostic *> *diagnostics =
		MADCLIAuthoringValidateProgram(program, bindings.sources, schemas);
	if (diagnostics.count > 0) return MADCLIAuthoringDiagnosticsFailure(diagnostics);
	NSError *buildError = nil;
	MADHeadlessDocument *document = [MADCLIEditingProfile buildDocumentAtURL: outURL
																 fromProgram: program
																	 sources: bindings.sources
																	 schemas: schemas
																	   error: &buildError];
	if (document == nil) return MADCLIAuthoringFailure(buildError, @"E_UNREPRESENTABLE", @"save");
	NSData *bytes = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: out] options: 0 error: NULL];
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *root = model.rootQuery ?: model.defaultDatabase.defaultQuery;
	NSMutableArray<NSString *> *outputs = [NSMutableArray array];
	if (root != nil) {
		if ([root isComposing]) {
			for (RptqQueryField *field in [root orderedOutputFieldsWithError: NULL] ?: @[]) {
				[outputs addObject: field.outputKey ?: @""];
			}
		} else {
			for (RptqQueryTable *table in root.hasQueryTables) {
				for (RptqQueryField *field in [table.hasQueryFields.allObjects sortedArrayUsingComparator:
					^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
					return [a.databaseSchemaField.name compare: b.databaseSchemaField.name];
				}]) {
					[outputs addObject: field.databaseSchemaField.name ?: @""];
				}
			}
		}
	}
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"saved %@ (%lu bytes, %lu output%@)",
							 out, (unsigned long)bytes.length, (unsigned long)outputs.count,
							 outputs.count == 1 ? @"" : @"s"]];
	}
	return [MADCLIOutcome successWithBody: @{
		@"path": out,
		@"bytes": @(bytes.length),
		@"queries": @(program.queries.count),
		@"outputs": outputs,
		@"layout": @YES,
		@"liveValidation": liveValidation ? @"passed" : @"pending",
	}];
}


static MADCLIOutcome *MADCLIMadQLEmitCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"madql emit needs DOC.");
	NSURL *url = [NSURL fileURLWithPath: [context resolvePath: context.operands.firstObject]];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, url, &failure);
	if (document == nil) return failure;
	NSError *emitError = nil;
	NSString *text = nil;
	if (document.storeContext.store.isMADQLStore) {
		text = [MADQLDocumentAuthoring canonicalTextForStore: document.storeContext.store error: &emitError];
	} else {
		text = [MADCLIEditingProfile emitProgramTextFromDocument: document error: &emitError];
	}
	if (text == nil) return MADCLIAuthoringFailure(emitError, @"E_UNREPRESENTABLE", @"emit");
	MADCLIOutcome *written = MADCLIAuthoringWriteText(context, text, url.lastPathComponent, &failure);
	if (written == nil) return failure;
	if (context.jsonRequested) {
		NSMutableDictionary *body = [written.body mutableCopy] ?: [NSMutableDictionary dictionary];
		if (body[@"path"] == nil) body[@"program"] = text;
		written.body = body;
	}
	return written;
}


static MADCLIOutcome *MADCLIMadQLApplyCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"madql apply needs PROGRAM.");
	NSString *against = [context.options stringForOptionNamed: @"against"];
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (against.length == 0 || outOption.length == 0) {
		return MADCLIAuthoringUsage(@"madql apply needs --against DOC and --out NEW.");
	}
	NSString *documentPath = [context resolvePath: against];
	NSString *out = [context resolvePath: outOption];
	if ([documentPath isEqualToString: out]) {
		return MADCLIAuthoringUsage(@"madql apply writes a new document; --out cannot be --against.");
	}
	NSError *readError = nil;
	NSString *text = MADCLIAuthoringReadPath(context.operands.firstObject, &readError);
	if (text == nil) return MADCLIAuthoringFailure(readError, @"E_INPUT", @"read");
	MADCLIOutcome *failure = nil;
	NSString *ifMatch = [context.options stringForOptionNamed: @"if-match"];
	if (MADCLIAuthoringTextIsModernMADQL(text)) {
		MADQLStatement *program = MADCLIAuthoringParseModernStatement(text, &failure);
		if (program == nil) return failure;
		MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
		if (document == nil) return failure;
		if (!document.storeContext.store.isMADQLStore) {
			return MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_UNSUPPORTED",
				@"The program is modern MADQL, but the document has no revision-5 MADQL definition.", @"apply"),
				@"E_UNSUPPORTED", @"apply");
		}
		if ([[NSFileManager defaultManager] fileExistsAtPath: out]) {
			return MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_CONFLICT",
				[NSString stringWithFormat: @"The destination '%@' already exists.", out], @"output"), @"E_CONFLICT", @"output");
		}
		NSError *applyError = nil;
		if (![MADQLDocumentAuthoring applyProgram: program
									   toDocument: document
											outURL: [NSURL fileURLWithPath: out]
										  ifMatch: ifMatch
											error: &applyError]) {
			return MADCLIAuthoringFailure(applyError, @"E_OUTPUT", @"apply");
		}
		NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: out error: NULL];
		NSNumber *bytes = attributes[NSFileSize] ?: @0;
		NSUInteger queryCount = 0;
		NSError *reopenError = nil;
		MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: out] error: &reopenError];
		if (reopened != nil) {
			MADQLDocumentStoredProgram *stored = [MADQLDocumentPersistence readProgramFromStore: reopened.storeContext.store error: NULL];
			queryCount = stored.queryIDByNodeID.count;
		}
		if (!context.jsonRequested) {
			[context writeLine: [NSString stringWithFormat: @"applied %@ (%@ bytes)", out, bytes]];
		}
		return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": bytes,
												  @"queries": @(queryCount), @"madql": @YES }];
	}
	MADQLParseResult *parsed = MADQLParseProgram(text);
	if (!parsed.succeeded) {
		MADQLDiagnostic *diagnostic = parsed.diagnostics.firstObject;
		MADCLICommandError *parseError = [MADCLICommandError errorWithCode: @"E_SYNTAX"
																  reason: @"grammar"
																 message: diagnostic.message ?: @"The program could not be parsed."
																   phase: @"parse"];
		if (diagnostic.span != nil) {
			parseError.span = NSMakeRange(diagnostic.span.startByte, diagnostic.span.endByte - diagnostic.span.startByte);
		}
		return [MADCLIOutcome failure: parseError];
	}
	MADQLProgram *program = parsed.program;
	NSArray<MADCLIEditingDiagnostic *> *structuralDiagnostics =
		[MADCLIEditingProfile schemaIndependentDiagnosticsForProgram: program];
	if (structuralDiagnostics.count > 0) return MADCLIAuthoringDiagnosticsFailure(structuralDiagnostics);
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
	if (document == nil) return failure;
	// The document supplies the schema; no connection is opened.
	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources =
		MADCLISourceDescriptorsForDocument(document, NULL) ?: @{};
	NSMutableDictionary<NSString *, MADCLISourceSnapshot *> *schemas = [NSMutableDictionary dictionary];
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSMutableDictionary<NSString *, RptqDatabase *> *databaseByName = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query isComposing]) continue;
			NSString *name = query.name;
			if (model.rootQuery == nil && sources.count == 1) name = sources.allKeys.firstObject;
			if (name.length == 0) continue;
			databaseByName[name] = database;
			NSError *snapshotError = nil;
			MADCLISourceSnapshot *snapshot = MADCLISnapshotForDatabase(database, name, document.fileURL, &snapshotError);
			if (snapshot != nil) schemas[name] = snapshot;
		}
	}
	// A program source that the document does not name cannot be applied.
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *matchedSources = [NSMutableDictionary dictionary];
	for (MADQLSourceDeclaration *declaration in program.sources) {
		MADQLSourceDescriptor *descriptor = sources[declaration.symbol];
		if (descriptor == nil) {
			return MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The document has no source named '%@'.", declaration.symbol], @"bind"),
				@"E_BINDING", @"bind");
		}
		matchedSources[declaration.symbol] = descriptor;
		if (schemas[declaration.symbol] == nil) {
			return MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_SNAPSHOT",
				[NSString stringWithFormat: @"The document's schema for '%@' is unreadable.", declaration.symbol], @"apply"),
				@"E_SNAPSHOT", @"apply");
		}
	}
	NSArray<MADCLIEditingDiagnostic *> *diagnostics =
		MADCLIAuthoringValidateProgram(program, matchedSources, schemas);
	if (diagnostics.count > 0) return MADCLIAuthoringDiagnosticsFailure(diagnostics);
	NSError *applyError = nil;
	if (![MADCLIEditingProfile applyProgram: program
						   toDocumentAtURL: [NSURL fileURLWithPath: documentPath]
									outURL: [NSURL fileURLWithPath: out]
								   ifMatch: ifMatch
								 noClobber: YES
									 error: &applyError]) {
		return MADCLIAuthoringFailure(applyError, @"E_OUTPUT", @"apply");
	}
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: out error: NULL];
	NSNumber *bytes = attributes[NSFileSize] ?: @0;
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"applied %@ (%@ bytes)", out, bytes]];
	}
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": bytes,
											  @"queries": @(program.queries.count) }];
}


#pragma mark - layout

static MADCLIOutcome *MADCLILayoutEmitCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"layout emit needs DOC.");
	NSURL *url = [NSURL fileURLWithPath: [context resolvePath: context.operands.firstObject]];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, url, &failure);
	if (document == nil) return failure;
	RptqQuery *query = MADCLIAuthoringSelectQuery(context, document, &failure);
	if (query == nil) return failure;
	NSError *modelError = nil;
	NSDictionary *model = [MADCLILayoutInterchange modelForDocument: document query: query error: &modelError];
	if (model == nil) return MADCLIAuthoringFailure(modelError, @"E_LAYOUT", @"layout");
	NSData *data = MADCLIJSONLine(model, &modelError);
	if (data == nil) return MADCLIAuthoringFailure(modelError, @"E_OUTPUT", @"output");
	NSString *out = [context.options stringForOptionNamed: @"out"];
	if (out.length == 0 || [out isEqualToString: @"-"]) {
		if (context.jsonRequested) {
			return MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_USAGE",
				@"--json needs --out PATH; the model cannot share stdout with the envelope.", @"parse"),
				@"E_USAGE", @"parse");
		}
		[context writeData: data];
		return [MADCLIOutcome success];
	}
	NSString *path = [context resolvePath: out];
	if (!MADCLIWriteArtifact(data, [NSURL fileURLWithPath: path], NO, &modelError)) {
		return MADCLIAuthoringFailure(modelError, @"E_OUTPUT", @"output");
	}
	return [MADCLIOutcome successWithBody: @{ @"path": path, @"bytes": @(data.length) }];
}

static MADCLIOutcome *MADCLILayoutInitCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"layout init needs DOC.");
	NSString *style = [context.options stringForOptionNamed: @"style"];
	if (![style isEqualToString: @"table"]) {
		return MADCLIAuthoringUsage(@"layout init supports --style table.");
	}
	NSURL *url = [NSURL fileURLWithPath: [context resolvePath: context.operands.firstObject]];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, url, &failure);
	if (document == nil) return failure;
	RptqQuery *query = MADCLIAuthoringSelectQuery(context, document, &failure);
	if (query == nil) return failure;
	NSError *modelError = nil;
	NSDictionary *model = [MADCLILayoutInterchange tableModelForDocument: document query: query error: &modelError];
	if (model == nil) return MADCLIAuthoringFailure(modelError, @"E_LAYOUT", @"layout");
	NSData *data = MADCLIJSONLine(model, &modelError);
	if (data == nil) return MADCLIAuthoringFailure(modelError, @"E_OUTPUT", @"output");
	NSString *path = [context resolvePath: [context.options stringForOptionNamed: @"out"]];
	if (!MADCLIWriteArtifact(data, [NSURL fileURLWithPath: path], YES, &modelError)) {
		return MADCLIAuthoringFailure(modelError, @"E_OUTPUT", @"output");
	}
	return [MADCLIOutcome successWithBody: @{ @"path": path, @"bytes": @(data.length),
											  @"style": @"table" }];
}

static MADCLIOutcome *MADCLILayoutCheckCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"layout check needs LAYOUT.");
	NSString *against = [context.options stringForOptionNamed: @"against"];
	if (against.length == 0) return MADCLIAuthoringUsage(@"layout check needs --against DOC.");
	NSError *readError = nil;
	id object = MADCLIStrictJSONObjectFromFile([context resolvePath: context.operands.firstObject], &readError);
	if (object == nil) return MADCLIAuthoringFailure(readError, @"E_INPUT", @"read");
	NSURL *url = [NSURL fileURLWithPath: [context resolvePath: against]];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, url, &failure);
	if (document == nil) return failure;
	RptqQuery *query = MADCLIAuthoringSelectQuery(context, document, &failure);
	if (query == nil) return failure;
	NSArray<NSDictionary *> *diagnostics = [MADCLILayoutInterchange checkModel: object
																	 document: document
																		query: query
																		error: &readError];
	if (diagnostics == nil) return MADCLIAuthoringFailure(readError, @"E_LAYOUT", @"layout");
	BOOL valid = YES;
	NSMutableArray *errors = [NSMutableArray array];
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) { valid = NO; [errors addObject: diagnostic]; }
	}
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: @{ @"valid": @(valid),
																@"diagnostics": diagnostics }];
	if (!valid) {
		outcome.status = MADCLIExitStatusValidation;
		MADCLICommandError *commandError = [MADCLICommandError errorWithCode: @"E_LAYOUT"
															   reason: @"invalid_layout"
															  message: errors.firstObject[@"message"] ?: @"The layout is invalid."
																phase: @"layout"];
		outcome.error = commandError;
	}
	return outcome;
}

static MADCLIOutcome *MADCLILayoutApplyCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"layout apply needs LAYOUT.");
	NSString *against = [context.options stringForOptionNamed: @"against"];
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (against.length == 0 || outOption.length == 0) {
		return MADCLIAuthoringUsage(@"layout apply needs --against DOC and --out NEW.");
	}
	NSString *documentPath = [context resolvePath: against];
	NSString *out = [context resolvePath: outOption];
	if ([documentPath isEqualToString: out]) {
		return MADCLIAuthoringUsage(@"layout apply writes a new document; --out cannot be --against.");
	}
	NSString *ifMatch = [context.options stringForOptionNamed: @"if-match"];
	if (ifMatch.length > 0) {
		NSString *digest = MADCLIFileDigest([NSURL fileURLWithPath: documentPath]);
		if (digest == nil || ![digest.lowercaseString isEqualToString: ifMatch.lowercaseString]) {
			return MADCLIOutcomeForAuthoringError(MADCLIAuthoringError(@"E_CONFLICT",
				@"The document does not match --if-match.", @"apply"), @"E_CONFLICT", @"apply");
		}
	}
	NSError *readError = nil;
	id object = MADCLIStrictJSONObjectFromFile([context resolvePath: context.operands.firstObject], &readError);
	if (object == nil) return MADCLIAuthoringFailure(readError, @"E_INPUT", @"read");
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
	if (document == nil) return failure;
	RptqQuery *query = MADCLIAuthoringSelectQuery(context, document, &failure);
	if (query == nil) return failure;
	if (![MADCLILayoutInterchange applyModel: object document: document query: query error: &readError]) {
		return MADCLIAuthoringFailure(readError, @"E_LAYOUT", @"layout");
	}
	NSString *temporary = [out.stringByDeletingLastPathComponent stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-layout-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporary];
	if (![document writeToURL: temporaryURL reproducible: NO error: &readError]) {
		return MADCLIAuthoringFailure(readError, @"E_OUTPUT", @"output");
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil) return MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_OUTPUT",
		@"The written document could not be read back.", @"output"), @"E_OUTPUT", @"output");
	if (!MADCLIWriteArtifact(bytes, [NSURL fileURLWithPath: out], YES, &readError)) {
		return MADCLIAuthoringFailure(readError, @"E_OUTPUT", @"output");
	}
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": @(bytes.length),
											  @"query": @(query.identifier) }];
}

static MADCLIOutcome *MADCLILayoutVerifyCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"layout verify needs DOC.");
	NSURL *url = [NSURL fileURLWithPath: [context resolvePath: context.operands.firstObject]];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, url, &failure);
	if (document == nil) return failure;
	RptqQuery *query = MADCLIAuthoringSelectQuery(context, document, &failure);
	if (query == nil) return failure;
	BOOL hasGenerationOption = [context.options hasOptionNamed: @"generation"];
	NSString *generation = hasGenerationOption ? [context.options stringForOptionNamed: @"generation"] : nil;
	if (hasGenerationOption && generation.length == 0) {
		return MADCLIAuthoringUsage(@"--generation needs a token.");
	}
	NSDictionary<NSString *, id> *parameterValues = nil;
	if (document.storeContext.store.isMADQLStore) {
		NSError *parameterError = nil;
		MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:
			document.storeContext.store error: &parameterError];
		if (program == nil) {
			return MADCLIAuthoringFailure(parameterError, @"E_INPUT", @"read");
		}
		if (!MADCLIValidateParameterOptionsForStatement(context, program.statement, YES,
													   &parameterValues, &parameterError)) {
			return MADCLIAuthoringFailure(parameterError, @"E_BINDING", @"bind");
		}
	}
	MADCLIGenerationPins *generationPins = [[MADCLIGenerationPins alloc] init];
	if (hasGenerationOption) {
		NSError *generationError = nil;
		NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
		BOOL selected = MADPublicationWithLock(cacheDirectory, -1, &generationError, ^BOOL(NSError **lockError) {
			NSDictionary *manifest = nil;
			MADCLIReceiptState state = MADCLIReadReceiptWithParameters(document, parameterValues, &manifest, lockError);
			if (state == MADCLIReceiptStateInvalid) return NO;
			if (state != MADCLIReceiptStateValid) {
				if (lockError) *lockError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The document has no generation receipt; refresh it once under this build.",
					@"layout", nil, nil);
				return NO;
			}
			if (!MADCLIVerifyGenerationWithParameters(manifest, document, generation, parameterValues, lockError) ||
				![generationPins pinGeneration: generation inCacheDirectory: cacheDirectory
								  alreadyLocked: YES error: lockError] ||
				!MADCLIInstallGeneration(document, manifest, generation, lockError)) {
				return NO;
			}
			return YES;
		});
		if (!selected) return MADCLIAuthoringFailure(generationError, @"E_GENERATION", @"read");
	} else if (MADCLIDocumentSupportsGenerationReceipts(document)) {
		NSError *loadError = nil;
		NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
		BOOL loaded = MADPublicationWithLock(cacheDirectory, -1, &loadError, ^BOOL(NSError **lockError) {
			NSDictionary *manifest = nil;
			MADCLIReceiptState state = MADCLIReadReceiptWithParameters(document, parameterValues, &manifest, lockError);
			if (state == MADCLIReceiptStateInvalid) return NO;
			if (state == MADCLIReceiptStateValid) {
				NSString *rootGeneration = manifest[@"generation"];
				if (![rootGeneration isKindOfClass: [NSString class]] ||
					![generationPins pinGeneration: rootGeneration inCacheDirectory: cacheDirectory
										alreadyLocked: YES error: lockError] ||
					!MADCLIInstallGeneration(document, manifest, rootGeneration, lockError)) {
					return NO;
				}
				return YES;
			}
			[document resetCache];
			if (document.currentResult == nil) {
				NSError *legacyError = MADCLIPublicationLoadError(document);
				if (legacyError != nil) {
					if (lockError) *lockError = legacyError;
					return NO;
				}
			}
			return YES;
		});
		if (!loaded) return MADCLIAuthoringFailure(loadError, @"E_GENERATION", @"read");
	}
	NSString *labelsPath = [context.options stringForOptionNamed: @"labels"];
	NSString *reportLocale = [context.options stringForOptionNamed: @"report-locale"];
	NSString *timeZone = [context.options stringForOptionNamed: @"time-zone"];
	if (timeZone.length > 0 && ![timeZone isEqualToString: @"UTC"] && ![timeZone isEqualToString: @"Etc/UTC"]) {
		return MADCLIAuthoringUsage(@"This build applies only UTC as --time-zone for report data.");
	}
	if (labelsPath.length > 0) {
		NSError *labelError = nil;
		NSDictionary *catalog = MADCLIStrictJSONObjectFromFile([context resolvePath: labelsPath], &labelError);
		if (catalog == nil) return MADCLIAuthoringFailure(labelError, @"E_INPUT", @"labels");
		if (reportLocale.length > 0 && ![catalog[@"reportLocale"] isEqual: reportLocale]) {
			return MADCLIAuthoringUsage([NSString stringWithFormat:
				@"The label catalog targets '%@', not --report-locale '%@'.",
				catalog[@"reportLocale"] ?: @"?", reportLocale]);
		}
		if (!MADCLIApplyLabelCatalog(document, catalog, &labelError)) {
			return MADCLIAuthoringFailure(labelError, @"E_LAYOUT", @"labels");
		}
	} else if (reportLocale.length > 0) {
		return MADCLIAuthoringUsage(@"--report-locale needs --labels FILE; the report has no translated text otherwise.");
	}
	NSArray<NSDictionary *> *issues = [MADCLILayoutInterchange verifyDocument: document query: query];
	BOOL valid = YES;
	for (NSDictionary *issue in issues) {
		if ([issue[@"severity"] isEqual: @"error"]) valid = NO;
	}
	MADDataResult *result = document.currentResult;
	NSMutableDictionary *body = [@{ @"valid": @(valid), @"diagnostics": issues,
									@"generation": result.identifier ?: [NSNull null] } mutableCopy];
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: body];
	if (!valid) {
		MADCLICommandError *commandError = [MADCLICommandError errorWithCode: @"E_LAYOUT"
															   reason: @"render_defect"
															  message: issues.firstObject[@"message"] ?: @"The layout does not render cleanly."
																phase: @"verify"];
		outcome.status = MADCLIExitStatusValidation;
		outcome.error = commandError;
	}
	return outcome;
}

static MADCLIOutcome *MADCLILayoutKindsCommand(MADCLIContext *context, NSError **error) {
	NSArray<NSDictionary *> *kinds = [MADCLILayoutInterchange kindCapabilities];
	NSString *filter = [context.options stringForOptionNamed: @"kind"];
	if (filter.length > 0) {
		NSPredicate *predicate = [NSPredicate predicateWithFormat: @"kind == %@", filter];
		kinds = [kinds filteredArrayUsingPredicate: predicate];
		if (kinds.count == 0) {
			return MADCLIAuthoringFailure(MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"'%@' is not an element kind in this build.", filter], @"parse"),
				@"E_INPUT", @"parse");
		}
	}
	return [MADCLIOutcome successWithBody: @{ @"kinds": kinds }];
}


static NSString *MADCLIQuotedResultComponent(NSString *value, NSString *driver) {
	if ([driver isEqualToString: @"mysql"]) {
		return [NSString stringWithFormat: @"`%@`", [value stringByReplacingOccurrencesOfString: @"`" withString: @"``"]];
	}
	if ([driver isEqualToString: @"sqlserver"]) {
		return [NSString stringWithFormat: @"[%@]", [value stringByReplacingOccurrencesOfString: @"]" withString: @"]]"]];
	}
	return [NSString stringWithFormat: @"\"%@\"", [value stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""]];
}

/// The column key the refresh path writes for a field: a composing output's
/// key, or the leaf SELECT's quoted `<tableAlias>.<field>` alias.
static NSString *MADCLIResultKeyForField(RptqQueryField *field) {
	if (field.outputKey.length > 0) return field.outputKey;
	NSString *driver = MADCLIDriverTokenForDatabase(field.inQueryTable.inQuery.inDatabase);
	NSString *table = [field.inQueryTable queryAlias];
	NSString *name = field.databaseSchemaField.name ?: @"";
	return [NSString stringWithFormat: @"%@.%@",
			MADCLIQuotedResultComponent(table, driver), MADCLIQuotedResultComponent(name, driver)];
}

#pragma mark - layout preview

static MADCLIOutcome *MADCLILayoutPreviewCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsage(@"layout preview needs DOC.");
	NSString *fixtureOption = [context.options stringForOptionNamed: @"fixture"];
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (fixtureOption.length == 0 || outOption.length == 0) {
		return MADCLIAuthoringUsage(@"layout preview needs --fixture FILE and --out PATH.");
	}
	NSString *documentPath = [context resolvePath: context.operands.firstObject];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
	if (document == nil) return failure;
	RptqQuery *query = MADCLIAuthoringSelectQuery(context, document, &failure);
	if (query == nil) return failure;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];

	id fixture = MADCLIStrictJSONObjectFromFile([context resolvePath: fixtureOption], error);
	if (fixture == nil) return MADCLIAuthoringFailureOutcome(error ? *error : nil, @"E_INPUT", @"read");
	if (![fixture[@"version"] isKindOfClass: [NSNumber class]] || [fixture[@"version"] integerValue] != 1) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_UNSUPPORTED",
			@"The preview fixture version is not 1.", @"preview"), @"E_UNSUPPORTED", @"preview");
	}
	NSArray *columns = fixture[@"columns"];
	NSArray *rows = fixture[@"rows"];
	if (![columns isKindOfClass: [NSArray class]] || columns.count == 0 ||
		![rows isKindOfClass: [NSArray class]]) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
			@"The fixture needs an ordered columns array and a rows array.", @"preview"), @"E_INPUT", @"preview");
	}
	// The document's field keys, plus each field's bare name when unique.
	NSMutableDictionary<NSString *, RptqQueryField *> *fieldByKey = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSMutableArray<RptqQueryField *> *> *byName = [NSMutableDictionary dictionary];
	NSMutableArray<RptqQueryField *> *fields = [NSMutableArray array];
	if ([query isComposing]) {
		[fields addObjectsFromArray: [query orderedOutputFieldsWithError: NULL] ?: @[]];
	} else {
		for (RptqQueryTable *table in query.hasQueryTables) {
			[fields addObjectsFromArray: [table.hasQueryFields.allObjects sortedArrayUsingComparator:
				^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				return [a.databaseSchemaField.name compare: b.databaseSchemaField.name];
			}]];
		}
	}
	for (RptqQueryField *field in fields) {
		NSString *key = [MADCLILayoutInterchange fieldKeyForField: field];
		if (key.length > 0) fieldByKey[key] = field;
		NSString *name = field.databaseSchemaField.name;
		if (name.length > 0) {
			NSMutableArray *list = byName[name] ?: [NSMutableArray array];
			[list addObject: field];
			byName[name] = list;
		}
	}
	NSMutableArray<MADDataColumn *> *dataColumns = [NSMutableArray arrayWithCapacity: columns.count];
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity: columns.count];
	for (NSDictionary *column in columns) {
		NSString *key = [column isKindOfClass: [NSDictionary class]] ? column[@"key"] : nil;
		NSString *type = [column isKindOfClass: [NSDictionary class]] ? column[@"type"] : nil;
		if (![key isKindOfClass: [NSString class]] || key.length == 0) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
				@"A fixture column needs a key.", @"preview"), @"E_INPUT", @"preview");
		}
		RptqQueryField *field = fieldByKey[key];
		if (field == nil && byName[key].count == 1) field = byName[key].firstObject;
		if (field == nil) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"The fixture key '%@' is not an output of this query.", key],
				@"preview"), @"E_INPUT", @"preview");
		}
		if ([type isKindOfClass: [NSString class]] &&
			![type isEqualToString: MADCLIStableDataTypeName(field.databaseSchemaField.dataType)]) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"The fixture type '%@' does not match '%@' for '%@'.",
				 type, MADCLIStableDataTypeName(field.databaseSchemaField.dataType), key],
				@"preview"), @"E_INPUT", @"preview");
		}
		NSString *resultKey = MADCLIResultKeyForField(field);
		MADDataColumn *dataColumn = [MADDataColumn newDataColumnWithIdentifier: resultKey];
		dataColumn.fieldName = resultKey;
		dataColumn.caption = key;
		dataColumn.type = field.databaseSchemaField.dataType;
		dataColumn.dataPercision = field.databaseSchemaField.decimals;
		[dataColumns addObject: dataColumn];
		[keys addObject: resultKey];
	}
	NSString *fixtureQuery = fixture[@"query"];
	if ([fixtureQuery isKindOfClass: [NSNumber class]] && [fixtureQuery longLongValue] != query.identifier) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
			[NSString stringWithFormat: @"The fixture names query %@, but this layout selects %lld.",
			 fixtureQuery, (long long)query.identifier], @"preview"), @"E_INPUT", @"preview");
	}
	if ([context.options hasOptionNamed: @"labels"]) {
		NSError *labelError = nil;
		NSDictionary *catalog = MADCLIStrictJSONObjectFromFile(
			[context resolvePath: [context.options stringForOptionNamed: @"labels"]], &labelError);
		if (catalog == nil || !MADCLIApplyLabelCatalog(document, catalog, &labelError)) {
			return MADCLIAuthoringFailureOutcome(labelError, @"E_LAYOUT", @"labels");
		}
	}

	NSString *temporaryRoot = [MADURLFactory newURLLocalTemporaryDirectory].path;
	NSString *directory = temporaryRoot.length > 0
		? [temporaryRoot stringByAppendingPathComponent:
			[NSString stringWithFormat: @"mad-preview-%@", [[NSUUID UUID] UUIDString]]]
		: nil;
	NSError *previewDirectoryError = nil;
	if (directory.length == 0 ||
		![MADPrivateStorage prepareManagedDirectoryAtURL: [NSURL fileURLWithPath: directory isDirectory: YES]
										 createIfMissing: YES
												   error: &previewDirectoryError]) {
		return MADCLIAuthoringFailureOutcome(previewDirectoryError ?: MADCLIAuthoringError(@"E_OUTPUT",
			@"The preview workspace could not be created.", @"preview"), @"E_OUTPUT", @"preview");
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: 1
													cacheDirectory: [NSURL fileURLWithPath: directory]];
	table.name = @"preview";
	for (MADDataColumn *column in dataColumns) [table addColumn: column];
	NSUInteger rowIndex = 0;
	for (NSArray *row in rows) {
		if (![row isKindOfClass: [NSArray class]] || row.count != dataColumns.count) {
			[table closeConnections];
			[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"Fixture row %lu does not match the column count.", (unsigned long)rowIndex],
				@"preview"), @"E_INPUT", @"preview");
		}
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: row.count];
		for (NSUInteger i = 0; i < row.count; i++) {
			id value = row[i];
			if (value == [NSNull null]) [values addObject: [NSNull null]];
			else if ([value isKindOfClass: [NSString class]]) [values addObject: value];
			else if ([value isKindOfClass: [NSNumber class]]) [values addObject: value];
			else {
				[table closeConnections];
				[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
				return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
					@"A fixture cell must be a string, number or null.", @"preview"), @"E_INPUT", @"preview");
			}
		}
		NSError *rowError = nil;
		if (![table addRow: values error: &rowError]) {
			[table closeConnections];
			[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
			return MADCLIAuthoringFailureOutcome(rowError, @"E_INPUT", @"preview");
		}
		rowIndex++;
	}
	MADDataResult *result = [[MADDataResult alloc] initWithIdentifier: @"preview"
															dataTable: table
													   rowDatabaseURL: table.rowDatabaseURL
														 columnMapURL: nil];
	BOOL isRoot = [query isLayoutRootInDocument: model];
	if (![document installResult: result forQueryIdentifier: query.identifier isRoot: isRoot error: &failure]) {
		[table closeConnections];
		[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
		return failure ?: MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_LAYOUT",
			@"The synthetic result could not be installed.", @"preview"), @"E_LAYOUT", @"preview");
	}
	if ([document respondsToSelector: @selector(setRenderQueryIdentifier:)]) {
		[(id)document setRenderQueryIdentifier: query.identifier];
	}
	NSString *out = [context resolvePath: outOption];
	if ([[NSFileManager defaultManager] fileExistsAtPath: out]) {
		[table closeConnections];
		[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_CONFLICT",
			[NSString stringWithFormat: @"The destination '%@' already exists.", out], @"output"),
			@"E_CONFLICT", @"output");
	}
	Class exporterClass = [MADReportExporterRegistry exporterClassForFormat: @"html"];
	if (exporterClass == Nil || ![exporterClass isAvailable]) {
		[table closeConnections];
		[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_UNSUPPORTED",
			@"This build has no HTML renderer for the preview.", @"preview"), @"E_UNSUPPORTED", @"preview");
	}
	NSString *temporary = [out stringByAppendingString: @".preview-tmp"];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporary];
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *exportError = nil;
	BOOL exported = [exporter respondsToSelector: @selector(exportDocument:query:toURL:options:error:)]
		? [exporter exportDocument: document query: isRoot ? nil : query toURL: temporaryURL options: 0 error: &exportError]
		: [exporter exportDocument: document toURL: temporaryURL options: 0 error: &exportError];
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
	if (!exported) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		return MADCLIAuthoringFailureOutcome(exportError, @"E_OUTPUT", @"preview");
	}
	NSString *html = [NSString stringWithContentsOfURL: temporaryURL encoding: NSUTF8StringEncoding error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (html == nil) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_OUTPUT",
			@"The preview HTML could not be read back.", @"output"), @"E_OUTPUT", @"output");
	}
	NSString *style = @"<style>.mad-preview-banner{position:fixed;top:0;left:0;right:0;z-index:9999;"
		"background:#b45309;color:#fff;font:600 12px/1.5 -apple-system,system-ui,sans-serif;"
		"text-align:center;padding:4px 8px}.page::after{content:\"SAMPLE DATA\";position:absolute;"
		"top:6px;right:8px;font:600 10px sans-serif;color:#b45309;letter-spacing:.08em}</style>";
	NSString *banner = @"<div class=\"mad-preview-banner\">SAMPLE DATA — synthetic preview, not a published result</div>";
	NSMutableString *marked = [html mutableCopy];
	NSRange head = [marked rangeOfString: @"</head>"];
	if (head.location != NSNotFound) [marked insertString: style atIndex: head.location];
	else [marked insertString: style atIndex: 0];
	NSRange body = [marked rangeOfString: @"<body"];
	if (body.location != NSNotFound) {
		NSRange close = [marked rangeOfString: @">" options: 0 range: NSMakeRange(body.location, marked.length - body.location)];
		if (close.location != NSNotFound) [marked insertString: banner atIndex: close.location + 1];
	}
	NSData *data = [marked dataUsingEncoding: NSUTF8StringEncoding];
	if (!MADCLIWriteArtifact(data, [NSURL fileURLWithPath: out], YES, &exportError)) {
		return MADCLIAuthoringFailureOutcome(exportError, @"E_OUTPUT", @"output");
	}
	NSUInteger pages = 1;
	NSArray<NSString *> *pageParts = [marked componentsSeparatedByString: @"class=\"page"];
	if (pageParts.count > 1) pages = pageParts.count - 1;
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": @(data.length),
											  @"pages": @(pages), @"sample": @YES,
											  @"query": @(query.identifier) }];
}

#pragma mark - Registration

static void MADCLIRegisterAuthoringCommand(MADCLICommandRegistry *registry,
										   NSString *path,
										   NSString *group,
										   NSString *summary,
										   NSString *usage,
										   NSArray<NSString *> *operandNames,
										   NSUInteger minimumOperands,
										   NSUInteger maximumOperands,
										   NSArray<MADCLIOptionSpec *> *options,
										   NSArray<NSString *> *requiredOptions,
										   NSString *effect,
										   MADCLICommandFunction function,
										   NSArray<NSString *> *examples) {
	MADCLICommandSpec *spec = [[MADCLICommandSpec alloc] init];
	spec.path = path;
	spec.group = group;
	spec.summary = summary;
	spec.summaryId = [NSString stringWithFormat: @"cli.command.%@.summary",
					  [path stringByReplacingOccurrencesOfString: @" " withString: @"."]];
	spec.usage = usage;
	spec.operandNames = operandNames ?: @[];
	spec.minimumOperands = minimumOperands;
	spec.maximumOperands = maximumOperands;
	spec.options = options ?: @[];
	spec.requiredOptions = requiredOptions ?: @[];
	spec.effect = effect;
	spec.function = function;
	spec.examples = examples ?: @[];
	[registry registerSpec: spec];
}

void MADCLIRegisterAuthoringCommands(MADCLICommandRegistry *registry) {
	NSMutableArray<MADCLIOptionSpec *> *createOptions = [NSMutableArray array];
	[createOptions addObject: [MADCLIOptionSpec flag: @"empty" summary: @"Create an empty composition workspace"]];
	[createOptions addObject: [MADCLIOptionSpec value: @"driver" summary: @"Driver token: sqlite3, mysql, postgres or sqlserver"]];
	[createOptions addObject: [MADCLIOptionSpec value: @"file" summary: @"The SQLite file"]];
	[createOptions addObject: [MADCLIOptionSpec value: @"host" summary: @"The server host"]];
	[createOptions addObject: [MADCLIOptionSpec value: @"port" summary: @"The server port"]];
	[createOptions addObject: [MADCLIOptionSpec value: @"database" summary: @"The database name"]];
	[createOptions addObject: [MADCLIOptionSpec value: @"server" summary: @"The SQL Server instance"]];
	[createOptions addObjectsFromArray: MADCLIAuthoringAuthOptions()];
	[createOptions addObjectsFromArray: MADCLIAuthoringLiveOptions()];
	[createOptions addObjectsFromArray: MADCLIAuthoringTransportOptions()];
	MADCLIRegisterAuthoringCommand(registry, @"create", @"Author",
		@"Create an empty workspace or capture a new source's schema",
		@"NEW (--empty | --driver TOKEN [connection]) [options]",
		@[ @"NEW" ], 1, 1, createOptions, @[], @"create", MADCLICreateCommand,
		@[ @"mad create empty.mad --empty",
		   @"mad create sales.mad --driver sqlite3 --file sales.sqlite3",
		   @"mad create sales.mad --driver postgres --host db --port 5432 --database sales --prompt" ]);

	NSMutableArray<MADCLIOptionSpec *> *saveOptions = [NSMutableArray array];
	[saveOptions addObject: MADCLIAuthoringBindingsOption()];
	[saveOptions addObject: [MADCLIOptionSpec value: @"out" summary: @"The new .mad document"]];
	[saveOptions addObject: [MADCLIOptionSpec repeatableValue: @"snapshot" summary: @"A captured catalog snapshot (offline mode)"]];
	[saveOptions addObject: [MADCLIOptionSpec flag: @"live" summary: @"Read authorized catalog metadata"]];
	[saveOptions addObjectsFromArray: MADCLIAuthoringAuthOptions()];
	[saveOptions addObjectsFromArray: MADCLIAuthoringLiveOptions()];
	[saveOptions addObjectsFromArray: MADCLIAuthoringTransportOptions()];
	MADCLIRegisterAuthoringCommand(registry, @"madql save", @"Author",
		@"Save a MADQL program as a portable document with a table layout",
		@"PROGRAM --bindings FILE --out NEW [options]",
		@[ @"PROGRAM" ], 1, 1, saveOptions, @[ @"bindings", @"out" ],
		@"conditional", MADCLIMadQLSaveCommand,
		@[ @"mad madql save orders.madql --bindings sources.json --snapshot orders.schema.json --out orders.mad",
		   @"mad madql save orders.madql --bindings sources.json --store user --out orders.mad" ]);

	MADCLIRegisterAuthoringCommand(registry, @"madql emit", @"Author",
		@"Write the document's canonical MADQL", @"DOC [--out PATH]",
		@[ @"DOC" ], 1, 1,
		@[ [MADCLIOptionSpec value: @"out" summary: @"Write the program to this file"] ],
		@[], @"offline", MADCLIMadQLEmitCommand,
		@[ @"mad madql emit orders.mad --out orders.madql" ]);

	NSMutableArray<MADCLIOptionSpec *> *applyOptions = [NSMutableArray array];
	MADCLIOptionSpec *applyAgainst = [MADCLIOptionSpec value: @"against" summary: @"The revision-5 MADQL document to update"];
	applyAgainst.summaryId = @"cli.option.againstTarget";
	[applyOptions addObject: applyAgainst];
	[applyOptions addObject: [MADCLIOptionSpec value: @"out" summary: @"The new .mad document"]];
	[applyOptions addObject: [MADCLIOptionSpec value: @"if-match" summary: @"Expected SHA-256 of the document bytes"]];
	MADCLIRegisterAuthoringCommand(registry, @"madql apply", @"Author",
		@"Apply a MADQL program while preserving the document layout", @"PROGRAM --against DOC --out NEW [options]",
		@[ @"PROGRAM" ], 1, 1, applyOptions, @[ @"against", @"out" ],
		@"create", MADCLIMadQLApplyCommand,
		@[ @"mad madql apply orders.madql --against orders.mad --out orders-v2.mad --if-match $HASH" ]);

	NSArray<MADCLIOptionSpec *> *layoutOptions = MADCLIAuthoringSelectionOptions();
	MADCLIRegisterAuthoringCommand(registry, @"layout emit", @"Author",
		@"Write the versioned layout model", @"DOC [NODE] [--out PATH]",
		@[ @"DOC" ], 1, 1,
		[layoutOptions arrayByAddingObjectsFromArray: @[ [MADCLIOptionSpec value: @"out" summary: @"Write the model to this file"] ]],
		@[], @"offline", MADCLILayoutEmitCommand,
		@[ @"mad layout emit orders.mad --out orders.layout.json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"layout init", @"Author",
		@"Generate a table layout model from the output keys", @"DOC [NODE] --style table --out PATH",
		@[ @"DOC" ], 1, 1,
		[layoutOptions arrayByAddingObjectsFromArray: @[
			[MADCLIOptionSpec value: @"style" summary: @"table"],
			[MADCLIOptionSpec value: @"out" summary: @"Write the model to this file"] ]],
		@[ @"style", @"out" ], @"create", MADCLILayoutInitCommand,
		@[ @"mad layout init orders.mad --style table --out orders.layout.json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"layout check", @"Author",
		@"Validate a layout model against a document", @"LAYOUT --against DOC [NODE]",
		@[ @"LAYOUT" ], 1, 1,
		[layoutOptions arrayByAddingObject: [MADCLIOptionSpec value: @"against" summary: @"The document it targets"]],
		@[ @"against" ], @"offline", MADCLILayoutCheckCommand,
		@[ @"mad layout check orders.layout.json --against orders.mad" ]);

	MADCLIRegisterAuthoringCommand(registry, @"layout apply", @"Author",
		@"Replace a document's layout from a model", @"LAYOUT --against DOC [NODE] --out NEW [options]",
		@[ @"LAYOUT" ], 1, 1,
		[layoutOptions arrayByAddingObjectsFromArray: @[
			[MADCLIOptionSpec value: @"against" summary: @"The document whose layout is replaced"],
			[MADCLIOptionSpec value: @"out" summary: @"The new .mad document"],
			[MADCLIOptionSpec value: @"if-match" summary: @"Expected SHA-256 of the document bytes"] ]],
		@[ @"against", @"out" ], @"create", MADCLILayoutApplyCommand,
		@[ @"mad layout apply orders.layout.json --against orders.mad --out orders-v2.mad" ]);

	MADCLIRegisterAuthoringCommand(registry, @"layout verify", @"Author",
		@"Walk a published generation and report rendering defects", @"DOC [NODE] [options]",
		@[ @"DOC" ], 1, 1,
		[layoutOptions arrayByAddingObjectsFromArray: @[
			[MADCLIOptionSpec value: @"generation" summary: @"Verify one retained generation by token"],
			[MADCLIOptionSpec repeatableValue: @"param" summary: @"Declared parameter NAME=JSON"],
			[MADCLIOptionSpec value: @"params" summary: @"JSON file of declared parameters"],
			[MADCLIOptionSpec value: @"report-locale" summary: @"The report language for an approved label catalog"],
			[MADCLIOptionSpec value: @"labels" summary: @"A checked label catalog applied at render time"],
			[MADCLIOptionSpec value: @"time-zone" summary: @"The presentation time zone (UTC only in this build)"] ]],
		@[], @"cache", MADCLILayoutVerifyCommand,
		@[ @"mad layout verify orders.mad --generation G2 --json" ]);




	NSMutableArray<MADCLIOptionSpec *> *captureOptions = [NSMutableArray array];
	[captureOptions addObject: MADCLIAuthoringBindingsOption()];
	[captureOptions addObject: [MADCLIOptionSpec value: @"source" summary: @"The logical source name or leaf id"]];
	[captureOptions addObject: [MADCLIOptionSpec value: @"out" summary: @"Write the snapshot here"]];
	[captureOptions addObject: [MADCLIOptionSpec flag: @"live" summary: @"Read authorized catalog metadata"]];
	[captureOptions addObjectsFromArray: MADCLIAuthoringAuthOptions()];
	[captureOptions addObjectsFromArray: MADCLIAuthoringLiveOptions()];
	[captureOptions addObjectsFromArray: MADCLIAuthoringTransportOptions()];

	MADCLIRegisterAuthoringCommand(registry, @"labels extract", @"Author",
		@"Extract eligible report text for translation", @"DOC --report-locale TAG --out PATH",
		@[ @"DOC" ], 1, 1,
		@[ [MADCLIOptionSpec value: @"report-locale" summary: @"The target BCP 47 language tag"],
		   [MADCLIOptionSpec value: @"out" summary: @"Write the label catalog here"] ],
		@[ @"report-locale", @"out" ], @"create", MADCLILabelsExtractCommand,
		@[ @"mad labels extract sales.mad --report-locale de-DE --out de.json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"labels check", @"Author",
		@"Check a label catalog against its document", @"FILE --against DOC [options]",
		@[ @"FILE" ], 1, 1,
		@[ [MADCLIOptionSpec value: @"against" summary: @"The document the catalog targets"],
		   [MADCLIOptionSpec flag: @"strict" summary: @"Treat missing or empty translations as errors"] ],
		@[ @"against" ], @"offline", MADCLILabelsCheckCommand,
		@[ @"mad labels check de.json --against sales.mad --strict --json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"sources capture", @"Discover",
		@"Capture a versioned catalog snapshot", @"(DOC|--bindings FILE) [options]",
		@[ @"DOC" ], 0, 1, captureOptions, @[ @"out" ], @"metadata", MADCLISourcesCaptureCommand,
		@[ @"mad sources capture --bindings sources.json --source sales --store user --out sales.schema.json",
		   @"mad sources capture sales.mad --source 2 --out sales.schema.json" ]);

	NSMutableArray<MADCLIOptionSpec *> *compareOptions = [NSMutableArray array];
	[compareOptions addObject: [MADCLIOptionSpec value: @"source" summary: @"The leaf id or source name"]];
	[compareOptions addObject: [MADCLIOptionSpec value: @"target" summary: @"The destination bindings source name"]];
	[compareOptions addObject: MADCLIAuthoringBindingsOption()];
	[compareOptions addObject: [MADCLIOptionSpec value: @"snapshot" summary: @"The captured snapshot"]];
	[compareOptions addObject: [MADCLIOptionSpec value: @"out" summary: @"Write the change plan here"]];
	MADCLIRegisterAuthoringCommand(registry, @"sources compare", @"Author",
		@"Generate a reviewable change plan from a snapshot", @"DOC [options]",
		@[ @"DOC" ], 1, 1, compareOptions, @[ @"source", @"snapshot", @"out" ], @"create",
		MADCLISourcesCompareCommand,
		@[ @"mad sources compare sales.mad --source 2 --snapshot prod.schema.json --out change.json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"sources check", @"Author",
		@"Validate a source change plan offline", @"PLAN --against DOC --snapshot FILE [options]",
		@[ @"PLAN" ], 1, 1,
		@[ [MADCLIOptionSpec value: @"against" summary: @"The document the plan targets"],
		   MADCLIAuthoringBindingsOption(),
		   [MADCLIOptionSpec value: @"snapshot" summary: @"The captured snapshot"] ],
		@[ @"against", @"snapshot" ], @"offline", MADCLISourcesCheckCommand,
		@[ @"mad sources check change.json --against sales.mad --snapshot prod.schema.json --json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"sources apply", @"Author",
		@"Apply a reviewed migration to a new report", @"PLAN --against DOC --snapshot FILE --out NEW [options]",
		@[ @"PLAN" ], 1, 1,
		@[ [MADCLIOptionSpec value: @"against" summary: @"The document the plan targets"],
		   MADCLIAuthoringBindingsOption(),
		   [MADCLIOptionSpec value: @"snapshot" summary: @"The captured snapshot"],
		   [MADCLIOptionSpec value: @"out" summary: @"The new .mad document"] ],
		@[ @"against", @"snapshot", @"out" ], @"create", MADCLISourcesApplyCommand,
		@[ @"mad sources apply change.json --against sales.mad --snapshot prod.schema.json --out sales-prod.mad" ]);

	MADCLIRegisterAuthoringCommand(registry, @"diff", @"Author",
		@"Compare two documents semantically", @"BEFORE AFTER [options]",
		@[ @"BEFORE", @"AFTER" ], 2, 2,
		@[ [MADCLIOptionSpec value: @"scope" summary: @"all, query, layout or sources"],
		   [MADCLIOptionSpec flag: @"exit-code" summary: @"Exit 10 when the selected scope differs"] ],
		@[], @"offline", MADCLIDiffCommand,
		@[ @"mad diff before.mad after.mad --scope all --exit-code" ]);

	MADCLIRegisterAuthoringCommand(registry, @"compose init", @"Author",
		@"Generate a composition manifest from existing reports", @"--input NAME=DOC... --out PATH",
		@[], 0, 0,
		@[ [MADCLIOptionSpec repeatableValue: @"input" summary: @"NAME=DOC for one imported report"],
		   [MADCLIOptionSpec value: @"out" summary: @"Write the manifest here"] ],
		@[ @"input", @"out" ], @"create", MADCLIComposeInitCommand,
		@[ @"mad compose init --input invoices=invoices.mad --input payments=payments.mad --out join.json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"compose check", @"Author",
		@"Validate imports, joins and outputs offline", @"MANIFEST",
		@[ @"MANIFEST" ], 1, 1, @[], @[], @"offline", MADCLIComposeCheckCommand,
		@[ @"mad compose check join.json --json" ]);

	MADCLIRegisterAuthoringCommand(registry, @"compose build", @"Author",
		@"Import and join saved documents offline", @"MANIFEST --out NEW",
		@[ @"MANIFEST" ], 1, 1,
		@[ [MADCLIOptionSpec value: @"out" summary: @"The new composed document"] ],
		@[ @"out" ], @"create", MADCLIComposeBuildCommand,
		@[ @"mad compose build join.json --out combined.mad" ]);


	MADCLIRegisterAuthoringCommand(registry, @"layout preview", @"Author",
		@"Render synthetic rows to a clearly marked HTML preview", @"DOC [NODE] --fixture FILE --out PATH [options]",
		@[ @"DOC" ], 1, 1,
		[layoutOptions arrayByAddingObjectsFromArray: @[
			[MADCLIOptionSpec value: @"fixture" summary: @"A typed synthetic rows JSON file"],
			[MADCLIOptionSpec value: @"out" summary: @"Write the preview HTML here"],
			[MADCLIOptionSpec value: @"report-locale" summary: @"The report language tag"],
			[MADCLIOptionSpec value: @"labels" summary: @"A checked label catalog"],
			[MADCLIOptionSpec value: @"time-zone" summary: @"The presentation time zone"] ]],
		@[ @"fixture", @"out" ], @"create", MADCLILayoutPreviewCommand,
		@[ @"mad layout preview sales.mad --fixture sales.rows.json --out preview.html" ]);

	MADCLIRegisterAuthoringCommand(registry, @"layout kinds", @"Author",
		@"List element kinds and their authoring capabilities", @"[--kind NAME]",
		@[], 0, 0,
		@[ [MADCLIOptionSpec value: @"kind" summary: @"Describe one kind"] ],
		@[], @"offline", MADCLILayoutKindsCommand,
		@[ @"mad layout kinds --json", @"mad layout kinds --kind aggregate --json" ]);
}
