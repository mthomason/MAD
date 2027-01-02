//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIKit.m
//  mad
//

#import "MADCLIKit.h"
#import "MADCLI.h"
#import "MADCLILocalization.h"
#import "MADCLIRowOutput.h"

#import <MAD/MADQLError.h>
#import <MAD/MADQLProgram.h>
#import <MADFoundation/MADCredentialProvider.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADFileSystemPath.h>

#include <stdlib.h>
#if defined(_WIN32)
#include <windows.h>
#include <io.h>
#endif

// 2: every invocation is parsed by the registry.  The seven shipped report
// verbs now report the rev 5 exit vocabulary and the --json envelope on the
// same argv, and `serve` is an ordinary registry command.
NSInteger MADCLICommandContractVersion = 2;

void MADCLIInstallOutputPathProviders(void) {
	MADCLISetFileReplaceURLProvider(^BOOL(NSURL *stagedURL, NSURL *destinationURL, NSError * _Nullable * _Nullable error) {
		return MADFileSystemReplaceFileAtomicallyFromPath(stagedURL.path, destinationURL.path, error);
	});
	MADCLISetStdoutSpoolURLProvider(^NSURL * _Nullable(NSString *identifier) {
		NSURL *url = [MADURLFactory newURLForTemporaryFileWithPurpose:@"cli-stdout"
															identifier:identifier
														 pathExtension:@"spool"];
		if (url == nil) return nil;
		NSString *nativePath = MADFileSystemNativePath(url.path);
		return nativePath.length > 0 ? [NSURL fileURLWithPath:nativePath isDirectory:NO] : nil;
	});
}

FILE *MADCLIOpenBinaryFile(NSString *path) {
	if (path.length == 0) return NULL;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) return NULL;
	FILE *file = _wfopen(wide, L"wb");
	free(wide);
	return file;
#else
	return fopen(path.fileSystemRepresentation, "wb");
#endif
}

FILE *MADCLIOpenExclusiveBinaryFile(NSString *path) {
	if (path.length == 0) { errno = EINVAL; return NULL; }
	FILE *file = NULL;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) { errno = EINVAL; return NULL; }
	int fd = _wopen(wide, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY, _S_IREAD | _S_IWRITE);
	int openError = fd < 0 ? errno : 0;
	free(wide);
	if (fd < 0) { errno = openError; return NULL; }
	file = _fdopen(fd, "wb");
	if (file == NULL) _close(fd);
#else
	int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0666);
	if (fd < 0) return NULL;
	file = fdopen(fd, "wb");
	if (file == NULL) close(fd);
#endif
	return file;
}

#pragma mark - Errors

@implementation MADCLICommandError

+ (instancetype)errorWithCode:(NSString *)code
					   reason:(NSString *)reason
					  message:(NSString *)message
						phase:(NSString *)phase {
	MADCLICommandError *error = [[MADCLICommandError alloc] init];
	error.code = code.length > 0 ? code : @"E_INTERNAL";
	error.reason = reason;
	error.message = message.length > 0 ? message : @"The command failed.";
	error.phase = phase;
	error.arguments = @[];
	error.span = NSMakeRange(NSNotFound, 0);
	return error;
}

- (NSDictionary *)JSONObject {
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"code"] = self.code;
	if (self.reason.length > 0) object[@"reason"] = self.reason;
	if (self.phase.length > 0) object[@"phase"] = self.phase;
	NSString *message = self.message;
	if (self.messageId.length > 0) {
		message = [[MADCLILocalization sharedLocalization] stringForMessageId: self.messageId
																	 fallback: self.message
																	arguments: self.arguments];
	}
	object[@"message"] = message;
	if (self.messageId.length > 0) object[@"messageId"] = self.messageId;
	if (self.arguments.count > 0) object[@"arguments"] = self.arguments;
	object[@"retryable"] = self.retryable ? @YES : @NO;
	if (self.queryId != nil) object[@"queryId"] = self.queryId;
	if (self.sourceName.length > 0) object[@"source"] = self.sourceName;
	if (self.fieldKey.length > 0) object[@"field"] = self.fieldKey;
	if (self.element != nil) object[@"element"] = self.element;
	if (self.publication.count > 0) object[@"publication"] = self.publication;
	if (self.span.location != NSNotFound) {
		object[@"span"] = @{ @"startByte": @(self.span.location),
							 @"endByte": @(self.span.location + self.span.length) };
	}
	return object;
}

- (MADCLIExitStatus)exitStatus {
	NSString *code = self.code;
	if ([code isEqualToString: @"E_USAGE"]) return MADCLIExitStatusUsage;
	if ([code isEqualToString: @"E_INPUT"]) return MADCLIExitStatusInput;
	if ([code isEqualToString: @"E_OUTPUT"] || [code isEqualToString: @"E_DELIVERY"]) return MADCLIExitStatusOutput;
	if ([code isEqualToString: @"E_CONFLICT"]) return MADCLIExitStatusConflict;
	// A static check failure is a validation failure even when its code is
	// E_SOURCE; the same code at execution time is exit 4.
	if (([self.phase isEqualToString: @"check"] || [self.phase isEqualToString: @"parse"] ||
		 [self.phase isEqualToString: @"validate"] || [self.phase isEqualToString: @"bind"]) &&
		![code isEqualToString: @"E_CREDENTIAL"] && [code hasPrefix: @"E_"]) {
		return MADCLIExitStatusValidation;
	}
	if ([code isEqualToString: @"E_DENIED"]) return MADCLIExitStatusDenied;
	if ([code isEqualToString: @"E_CANCELLED"]) return MADCLIExitStatusCancelled;
	if ([code isEqualToString: @"E_INTERNAL"]) return MADCLIExitStatusInternal;
	if ([code isEqualToString: @"E_SOURCE"] || [code isEqualToString: @"E_CREDENTIAL"] ||
		[code isEqualToString: @"E_QUERY"] || [code isEqualToString: @"E_LIMIT"] ||
		[code isEqualToString: @"E_TIMEOUT"] || [code isEqualToString: @"E_NO_RESULT"] ||
		[code isEqualToString: @"E_STALE"] || [code isEqualToString: @"E_GENERATION"]) {
		return MADCLIExitStatusExecution;
	}
	if ([code hasPrefix: @"E_"]) return MADCLIExitStatusValidation;
	return MADCLIExitStatusExecution;
}

@end

@implementation MADCLIOutcome

+ (instancetype)success { return [self successWithBody: @{}]; }

+ (instancetype)successWithBody:(NSDictionary<NSString *, id> *)body {
	MADCLIOutcome *outcome = [[MADCLIOutcome alloc] init];
	outcome.status = MADCLIExitStatusSuccess;
	outcome.body = body ?: @{};
	return outcome;
}

+ (instancetype)failure:(MADCLICommandError *)error {
	MADCLIOutcome *outcome = [[MADCLIOutcome alloc] init];
	outcome.error = error;
	outcome.status = error.exitStatus;
	outcome.body = @{};
	return outcome;
}

+ (instancetype)failureWithCode:(NSString *)code message:(NSString *)message {
	return [self failure: [MADCLICommandError errorWithCode: code reason: nil message: message phase: nil]];
}

- (NSDictionary *)envelopeForCommand:(NSString *)command {
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	[object addEntriesFromDictionary: self.body];
	object[@"ok"] = self.error == nil ? @YES : @NO;
	object[@"command"] = command;
	object[@"commandContractVersion"] = @(MADCLICommandContractVersion);
	if (self.error != nil) object[@"error"] = [self.error JSONObject];
	return object;
}

@end

#pragma mark - Options

@implementation MADCLIOptions

- (instancetype)initWithValues:(NSDictionary<NSString *, NSArray<NSString *> *> *)values {
	if (self = [super init]) {
		_values = [values copy];
	}
	return self;
}

- (BOOL)hasOptionNamed:(NSString *)name { return self.values[name] != nil; }

- (NSString *)stringForOptionNamed:(NSString *)name {
	return self.values[name].lastObject;
}

- (NSArray<NSString *> *)stringsForOptionNamed:(NSString *)name {
	return self.values[name] ?: @[];
}

- (BOOL)boolForOptionNamed:(NSString *)name default:(BOOL)defaultValue {
	if (![self hasOptionNamed: name]) return defaultValue;
	NSString *value = [self stringForOptionNamed: name];
	if (value.length == 0) return YES;
	NSString *lower = value.lowercaseString;
	if ([lower isEqualToString: @"no"] || [lower isEqualToString: @"false"] ||
		[lower isEqualToString: @"0"] || [lower isEqualToString: @"off"]) return NO;
	return YES;
}

- (NSNumber *)integerForOptionNamed:(NSString *)name
							minimum:(long long)minimum
							maximum:(long long)maximum
							  error:(NSError **)error {
	NSString *value = [self stringForOptionNamed: name];
	if (value == nil) return nil;
	NSScanner *scanner = [NSScanner scannerWithString: value];
	long long number = 0;
	if (![scanner scanLongLong: &number] || !scanner.isAtEnd || number < minimum || number > maximum) {
		if (error) *error = MADCLIUsageError([NSString stringWithFormat:
			@"--%@ needs a number between %lld and %lld, got '%@'.", name, minimum, maximum, value]);
		return nil;
	}
	return @(number);
}

@end

#pragma mark - Context

@implementation MADCLIContext

- (instancetype)init {
	if (self = [super init]) {
		_options = [[MADCLIOptions alloc] initWithValues: @{}];
		_operands = @[];
		_workingDirectory = [NSFileManager defaultManager].currentDirectoryPath ?: @"/";
		_output = stdout;
		_errorOutput = stderr;
		_color = NO;
	}
	return self;
}

- (NSString *)localizedString:(NSString *)messageId fallback:(NSString *)fallback arguments:(NSArray<NSString *> *)arguments {
	if (messageId.length == 0) return fallback;
	NSString *localized = [[MADCLILocalization sharedLocalization] stringForMessageId: messageId
																			 fallback: fallback
																			arguments: arguments];
	return localized.length > 0 ? localized : fallback;
}

- (NSString *)localized:(NSString *)messageId fallback:(NSString *)fallback, ... {
	va_list arguments;
	va_start(arguments, fallback);
	NSString *formatted = [[NSString alloc] initWithFormat: fallback arguments: arguments];
	va_end(arguments);
	return [self localizedString: messageId fallback: formatted arguments: @[]];
}

- (void)writeText:(NSString *)text {
	if (text.length == 0) return;
	fwrite(text.UTF8String, 1, [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding], self.output);
}

- (void)writeLine:(NSString *)line {
	[self writeText: line ?: @""];
	[self writeText: @"\n"];
}

- (void)writeErrorLine:(NSString *)line {
	[self writeText: @""];
	NSString *text = [line stringByAppendingString: @"\n"];
	fwrite(text.UTF8String, 1, [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding], self.errorOutput);
}

- (void)writeData:(NSData *)data {
	if (data.length > 0) fwrite(data.bytes, 1, data.length, self.output);
}

- (void)writeJSONObject:(NSDictionary *)object {
	NSError *error = nil;
	NSData *data = MADCLIJSONData(object, &error);
	if (data == nil) {
		MADCLICommandError *typed = MADCLIErrorFromNSError(error, @"E_INTERNAL");
		NSData *fallback = MADCLIJSONData(@{ @"ok": @NO,
											@"command": self.commandPath ?: @"",
											@"commandContractVersion": @(MADCLICommandContractVersion),
											@"error": [typed JSONObject] }, NULL);
		if (fallback != nil) [self writeData: fallback];
		return;
	}
	[self writeData: data];
}

- (NSString *)resolvePath:(NSString *)path {
	if (path.length == 0) return path;
	if ([path isEqualToString: @"-"]) return path;
	if (path.isAbsolutePath) return path;
	return [self.workingDirectory stringByAppendingPathComponent: path].stringByStandardizingPath;
}

@end

#pragma mark - Registry

static NSString *MADCLIOptionMessageId(NSString *name) {
	NSArray<NSString *> *parts = [name componentsSeparatedByString: @"-"];
	NSMutableString *camel = [NSMutableString stringWithString: parts.firstObject ?: @""];
	for (NSUInteger i = 1; i < parts.count; i++) {
		NSString *part = parts[i];
		if (part.length == 0) continue;
		[camel appendString: [[part substringToIndex: 1] uppercaseString]];
		[camel appendString: [part substringFromIndex: 1]];
	}
	return [@"cli.option." stringByAppendingString: camel];
}

@implementation MADCLIOptionSpec
+ (instancetype)flag:(NSString *)name summary:(NSString *)summary {
	MADCLIOptionSpec *spec = [[MADCLIOptionSpec alloc] init];
	spec.name = name;
	spec.takesValue = NO;
	spec.summary = summary;
	spec.summaryId = MADCLIOptionMessageId(name);
	return spec;
}
+ (instancetype)value:(NSString *)name summary:(NSString *)summary {
	MADCLIOptionSpec *spec = [[MADCLIOptionSpec alloc] init];
	spec.name = name;
	spec.takesValue = YES;
	spec.summary = summary;
	spec.summaryId = MADCLIOptionMessageId(name);
	return spec;
}
+ (instancetype)repeatableValue:(NSString *)name summary:(NSString *)summary {
	MADCLIOptionSpec *spec = [self value: name summary: summary];
	spec.repeatable = YES;
	return spec;
}
- (NSString *)contractValueType {
	if (!self.takesValue) return @"boolean";
	static NSSet<NSString *> *integers;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		integers = [NSSet setWithArray: @[ @"limit", @"offset", @"port", @"width", @"max-rows",
										   @"max-bytes", @"max-temp-bytes", @"timeout-ms",
										   @"max-age-seconds", @"if-revision" ]];
	});
	return [integers containsObject: self.name] ? @"integer" : @"string";
}
- (NSArray<NSString *> *)contractEnumValues {
	if ([self.name isEqualToString: @"transport"]) {
		return @[ @"verify-full", @"verify-ca", @"require", @"prefer", @"allow", @"disable" ];
	}
	if ([self.name isEqualToString: @"trust"]) return @[ @"system" ];
	if ([self.name isEqualToString: @"color"]) return @[ @"auto", @"always", @"never" ];
	if ([self.name isEqualToString: @"store"]) return @[ @"user" ];
	return nil;
}
@end

NSArray<MADCLIOptionSpec *> *MADCLIGlobalOptionSpecs(void) {
	static NSArray<MADCLIOptionSpec *> *specs;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		specs = @[
			[MADCLIOptionSpec flag: @"json" summary: @"Write one JSON object to stdout."],
			[MADCLIOptionSpec flag: @"quiet" summary: @"Suppress informational messages."],
			[MADCLIOptionSpec flag: @"verbose" summary: @"Add detail to stderr."],
			[MADCLIOptionSpec flag: @"non-interactive" summary: @"Reject prompts and interactive input."],
			[MADCLIOptionSpec value: @"locale" summary: @"Human language tag, for example pt-BR."],
			[MADCLIOptionSpec value: @"color" summary: @"auto, always or never; NO_COLOR is honoured."],
			[MADCLIOptionSpec flag: @"no-color" summary: @"Alias for --color=never."],
			[MADCLIOptionSpec flag: @"help" summary: @"Show this command's help."],
		];
	});
	return specs;
}

@implementation MADCLICommandSpec
- (instancetype)init {
	if (self = [super init]) {
		_operandNames = @[];
		_options = @[];
		_requiredOptions = @[];
		_examples = @[];
		_group = @"";
		_summary = @"";
	}
	return self;
}
- (BOOL)isAlias { return self.canonicalPath.length > 0; }
@end

@interface MADCLICommandRegistry ()
@property (nonatomic, strong) NSMutableArray<MADCLICommandSpec *> *mutableCommands;
@end

@implementation MADCLICommandRegistry

+ (instancetype)sharedRegistry {
	static MADCLICommandRegistry *registry;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		registry = [[MADCLICommandRegistry alloc] init];
	});
	return registry;
}

- (instancetype)init {
	if (self = [super init]) {
		_mutableCommands = [NSMutableArray array];
	}
	return self;
}

- (NSArray<MADCLICommandSpec *> *)commands { return [self.mutableCommands copy]; }

- (void)registerSpec:(MADCLICommandSpec *)spec {
	if (spec == nil) return;
	[self.mutableCommands addObject: spec];
}

- (void)registerSpecs:(NSArray<MADCLICommandSpec *> *)specs {
	[self.mutableCommands addObjectsFromArray: specs];
}

- (MADCLICommandSpec *)specForPath:(NSString *)path {
	for (MADCLICommandSpec *spec in self.mutableCommands) {
		if ([spec.path isEqualToString: path]) return spec;
	}
	return nil;
}

- (MADCLICommandSpec *)specForArguments:(NSArray<NSString *> *)arguments consumed:(NSUInteger *)consumed {
	MADCLICommandSpec *best = nil;
	NSUInteger bestCount = 0;
	for (MADCLICommandSpec *spec in self.mutableCommands) {
		NSArray<NSString *> *components = [spec.path componentsSeparatedByString: @" "];
		if (components.count > arguments.count) continue;
		BOOL matches = YES;
		for (NSUInteger i = 0; i < components.count; i++) {
			if (![components[i] isEqualToString: arguments[i]]) { matches = NO; break; }
		}
		if (matches && components.count > bestCount) {
			best = spec;
			bestCount = components.count;
		}
	}
	if (consumed) *consumed = bestCount;
	return best;
}

- (NSString *)canonicalPathForPath:(NSString *)path {
	MADCLICommandSpec *spec = [self specForPath: path];
	return spec.canonicalPath.length > 0 ? spec.canonicalPath : path;
}

@end

#pragma mark - Helpers

NSError *MADCLIUsageError(NSString *message) {
	return [NSError errorWithDomain: @"MADCLI" code: MADCLIExitStatusUsage
						   userInfo: @{ NSLocalizedDescriptionKey: message ?: @"Invalid invocation.",
										@"MADCLIUsage": @YES }];
}

NSError *MADCLIUsageMessageError(NSString *messageId, NSString *fallback, NSArray<NSString *> *arguments) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = fallback ?: @"Invalid invocation.";
	userInfo[@"MADCLIUsage"] = @YES;
	if (messageId.length > 0) userInfo[@"MADCLIMessageId"] = messageId;
	if (arguments.count > 0) userInfo[@"MADCLIMessageArguments"] = arguments;
	return [NSError errorWithDomain: @"MADCLI" code: MADCLIExitStatusUsage userInfo: userInfo];
}

NSString *MADCLILocalizedErrorText(NSError *error) {
	NSString *fallback = error.localizedDescription;
	id messageId = error.userInfo[@"MADCLIMessageId"];
	if (![messageId isKindOfClass: [NSString class]] || [messageId length] == 0) return fallback;
	id arguments = error.userInfo[@"MADCLIMessageArguments"];
	return [[MADCLILocalization sharedLocalization] stringForMessageId: messageId
															 fallback: fallback
															arguments: [arguments isKindOfClass: [NSArray class]] ? arguments : @[]];
}

NSData *MADCLIJSONData(id object, NSError **error) {
	if (![NSJSONSerialization isValidJSONObject: object]) {
		if (error) *error = [NSError errorWithDomain: @"MADCLI" code: 1 userInfo: @{
			NSLocalizedDescriptionKey: @"The JSON output could not be encoded." }];
		return nil;
	}
	NSData *encoded = [NSJSONSerialization dataWithJSONObject: object options: 0 error: error];
	if (encoded == nil) return nil;
	// GNUstep's writer pretty-prints; the contract is one object, and a stable
	// compact form across platforms is simpler for every script that reads it.
	NSMutableData *data = [NSMutableData dataWithCapacity: encoded.length + 1];
	const uint8_t *bytes = encoded.bytes;
	BOOL inString = NO;
	BOOL escaped = NO;
	for (NSUInteger i = 0; i < encoded.length; i++) {
		uint8_t byte = bytes[i];
		if (inString) {
			[data appendBytes: &byte length: 1];
			if (escaped) { escaped = NO; continue; }
			if (byte == '\\') { escaped = YES; continue; }
			if (byte == '"') inString = NO;
			continue;
		}
		if (byte == '"') { inString = YES; [data appendBytes: &byte length: 1]; continue; }
		if (byte == ' ' || byte == '\t' || byte == '\r' || byte == '\n') continue;
		[data appendBytes: &byte length: 1];
	}
	uint8_t newline = '\n';
	[data appendBytes: &newline length: 1];
	return data;
}

MADCLICommandError *MADCLIErrorFromNSError(NSError *error, NSString *fallbackCode) {
	if (error == nil) return [MADCLICommandError errorWithCode: fallbackCode reason: nil message: @"The command failed." phase: nil];

	MADCLICommandError *typed = [MADCLICommandError errorWithCode: fallbackCode
											 reason: nil
											message: error.localizedDescription ?: @"The command failed."
											  phase: nil];

	NSMutableDictionary *publicationInfo = [NSMutableDictionary dictionary];
	for (NSString *key in @[ @"MADCLIPublicationCommittedGeneration",
							 @"MADCLIPublicationPreviousGeneration",
							 @"MADCLIPublicationRollbackFailed" ]) {
		id value = error.userInfo[key];
		if (value != nil) publicationInfo[key] = value;
	}
	if (publicationInfo.count > 0) {
		typed.publication = @{ @"committedGeneration": publicationInfo[@"MADCLIPublicationCommittedGeneration"] ?: [NSNull null],
							   @"previousGeneration": publicationInfo[@"MADCLIPublicationPreviousGeneration"] ?: [NSNull null],
							   @"rollbackFailed": publicationInfo[@"MADCLIPublicationRollbackFailed"] ?: @NO };
	}

	if ([error.domain isEqualToString: MADQLErrorDomain]) {
		NSString *code = error.userInfo[MADQLDiagnosticCodeErrorKey];
		if (code.length > 0) typed.code = code;
		typed.phase = error.userInfo[MADQLPhaseErrorKey];
		typed.reason = error.userInfo[MADQLReasonErrorKey];
		typed.sourceName = error.userInfo[MADQLSourceNameErrorKey];
		typed.queryId = nil;
		NSArray *diagnostics = error.userInfo[MADQLDiagnosticsErrorKey];
		if ([diagnostics isKindOfClass: [NSArray class]] && diagnostics.count > 0) {
			MADQLDiagnostic *first = diagnostics.firstObject;
			if ([first isKindOfClass: [MADQLDiagnostic class]]) {
				typed.messageId = first.messageId;
				typed.arguments = first.arguments;
				if (first.span != nil && first.span.startByte != NSNotFound) {
					typed.span = NSMakeRange(first.span.startByte, first.span.endByte - first.span.startByte);
				}
			}
		}
		return typed;
	}

	if ([error.domain isEqualToString: MADCLIOutputErrorDomain]) {
		typed.code = error.code == MADCLIOutputErrorUnknownColumn ? @"E_USAGE" : @"E_OUTPUT";
		typed.phase = @"output";
		if (error.code == MADCLIOutputErrorUnknownColumn) typed.messageId = @"cli.error.usage";
		return typed;
	}
	if ([error.domain isEqualToString: MADCredentialProviderErrorDomain]) {
		typed.code = @"E_CREDENTIAL";
		typed.phase = @"credential";
		id reason = error.userInfo[MADCredentialProviderReasonErrorKey];
		if ([reason isKindOfClass: [NSString class]]) typed.reason = reason;
		return typed;
	}
	if ([error.domain isEqualToString: @"MADCLI"]) {
		if ([error.userInfo[@"MADCLIUsage"] boolValue]) {
			typed.code = @"E_USAGE";
		} else {
			typed.code = fallbackCode;
		}
		typed.phase = @"parse";
		id messageId = error.userInfo[@"MADCLIMessageId"];
		if ([messageId isKindOfClass: [NSString class]]) typed.messageId = messageId;
		id arguments = error.userInfo[@"MADCLIMessageArguments"];
		if ([arguments isKindOfClass: [NSArray class]]) typed.arguments = arguments;
	}
	// Never let an argv secret survive into a diagnostic.
	NSString *redacted = typed.message;
	NSRange credentials = [redacted rangeOfString: @"--credentials" options: NSCaseInsensitiveSearch];
	if (credentials.location != NSNotFound) {
		redacted = [redacted substringToIndex: credentials.location];
		redacted = [redacted stringByAppendingString: @"--credentials [redacted]"];
		typed.message = redacted;
	}
	return typed;
}

NSString *MADCLIExecutionCacheDirectory(void) {
	NSURL *url = [MADURLFactory newURLCacheFilesDirectoryForFilename: @"mad"];
	NSString *path = url.path;
	if (path.length == 0) return [MADURLFactory newURLLocalTemporaryDirectory].path;
	(void)[MADPrivateStorage prepareManagedDirectoryAtURL: url createIfMissing: YES error: NULL];
	return path;
}

NSDictionary *MADCLIExtendedVersionInfo(void) {
	NSMutableDictionary *info = [MADCLIEngineInfoDictionary() mutableCopy] ?: [NSMutableDictionary dictionary];
	NSString *appVersion = MADCLIBuildInfo()[@"MADAppVersion"];
	if ([appVersion isKindOfClass: [NSString class]]) info[@"appVersion"] = appVersion;
	info[@"commandContractVersion"] = @(MADCLICommandContractVersion);
	info[@"madqlVersions"] = @[ @1 ];
	BOOL headless = NSClassFromString(@"MADHeadlessDocument") != Nil;
	NSMutableArray *capabilities = [info[@"capabilities"] mutableCopy] ?: [NSMutableArray array];
	for (NSString *capability in @[ @"madql-standalone-1", @"madql-core-1", @"inspect-json",
								   @"result", @"credentials-v2", @"row-output", @"localization" ]) {
		if (![capabilities containsObject: capability]) [capabilities addObject: capability];
	}
	if (headless) {
		if (![capabilities containsObject: @"generation-pin"]) [capabilities addObject: @"generation-pin"];
	} else {
		[capabilities removeObject: @"generation-pin"];
		[capabilities removeObject: @"node-result"];
	}
	info[@"capabilities"] = capabilities;
	return info;
}

void MADCLITestTraceEvent(NSString *event, NSString *sourceName) {
	NSString *path = [NSProcessInfo processInfo].environment[@"MAD_CLI_TEST_TRACE"];
	if (path.length == 0) return;
	NSString *line = [NSString stringWithFormat: @"%@\t%@\n", event ?: @"", sourceName ?: @""];
	NSData *data = [line dataUsingEncoding: NSUTF8StringEncoding];
	if (!MADFileSystemPathExists(path, NULL)) {
		MADFileSystemCreateEmptyFileAtPath(path);
	}
	NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath: path];
	if (handle == nil) return;
	@try {
		[handle seekToEndOfFile];
		[handle writeData: data];
	} @catch (__unused NSException *exception) {
		// The observation hook must never change the operation it observes.
	}
	// Deliberately not @finally: Clang 20.1.8's IR generation crashes on this
	// @try/@catch/@finally shape in the Windows build.  Closing after the
	// handler runs on both paths the @finally covered.  See
	// docs/developers/build/windows.md §6b.1.
	[handle closeFile];
}
