//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIKit.h
//  mad
//
//  The shared command core: exit statuses, typed errors, parsed options, the
//  command context, the command registry and its descriptor.  Every command is
//  a function taking a context; the parser, help, capabilities, contract and
//  completion are generated from the same registry.
//

#ifndef MAD_MADCLIKit_h
#define MAD_MADCLIKit_h

#import <Foundation/Foundation.h>
#import <stdio.h>

NS_ASSUME_NONNULL_BEGIN

@protocol MADCLIVerifiedDeliveryProviding;

/// The rev 5 process vocabulary.  Every invocation, including the seven
/// shipped report verbs, reports these codes through the one dispatcher.
typedef NS_ENUM(int, MADCLIExitStatus) {
	MADCLIExitStatusSuccess		= 0,
	MADCLIExitStatusUsage		= 1,
	MADCLIExitStatusInput		= 2,
	MADCLIExitStatusServe		= 3,
	MADCLIExitStatusExecution	= 4,
	MADCLIExitStatusOutput		= 5,
	MADCLIExitStatusValidation	= 6,
	MADCLIExitStatusConflict	= 7,
	MADCLIExitStatusDenied		= 8,
	MADCLIExitStatusInternal	= 9,
	MADCLIExitStatusCancelled	= 130,
	MADCLIExitStatusDifference	= 10,
};

FOUNDATION_EXPORT NSInteger MADCLICommandContractVersion;

#pragma mark - Errors

/// One typed diagnostic for the JSON envelope and exit-status selection.
@interface MADCLICommandError : NSObject

@property (copy, nonatomic) NSString *code;			// E_USAGE, E_CREDENTIAL, ...
@property (copy, nonatomic, nullable) NSString *reason;	// endpoint_mismatch, ...
@property (copy, nonatomic, nullable) NSString *phase;	// parse, bind, connect, execute, output
@property (copy, nonatomic) NSString *message;		// invariant English
@property (copy, nonatomic, nullable) NSString *messageId;
@property (copy, nonatomic) NSArray<NSString *> *arguments;
@property (nonatomic) BOOL retryable;
@property (strong, nonatomic, nullable) NSNumber *queryId;
@property (copy, nonatomic, nullable) NSString *sourceName;
@property (copy, nonatomic, nullable) NSString *fieldKey;
@property (strong, nonatomic, nullable) NSNumber *element;
@property (copy, nonatomic, nullable) NSDictionary<NSString *, id> *publication;
@property (nonatomic) NSRange span;					// NSNotFound when absent

+ (instancetype)errorWithCode:(NSString *)code
					   reason:(nullable NSString *)reason
					  message:(NSString *)message
						phase:(nullable NSString *)phase;
- (NSDictionary *)JSONObject;
- (MADCLIExitStatus)exitStatus;

@end

/// A writer for a command whose JSON response is streamed because its body
/// holds too many rows to build in memory.  It writes the complete response
/// bytes (envelope included, ending in one LF) to `output`.
typedef BOOL (^MADCLIJSONStreamWriter)(FILE *output, NSError * _Nullable * _Nullable error);

/// The result of a command: an exit status, optional typed error and optional
/// JSON body fields merged into the success envelope.
@interface MADCLIOutcome : NSObject

@property (nonatomic) MADCLIExitStatus status;
@property (strong, nonatomic, nullable) MADCLICommandError *error;
@property (copy, nonatomic) NSDictionary<NSString *, id> *body;
/// When set on a successful outcome, the dispatcher calls this instead of
/// serializing -body / -envelopeForCommand:.
@property (copy, nonatomic, nullable) MADCLIJSONStreamWriter JSONStreamWriter;

+ (instancetype)success;
+ (instancetype)successWithBody:(NSDictionary<NSString *, id> *)body;
+ (instancetype)failure:(MADCLICommandError *)error;
+ (instancetype)failureWithCode:(NSString *)code message:(NSString *)message;

/// The full envelope: ok, command, commandContractVersion and the body/error.
- (NSDictionary *)envelopeForCommand:(NSString *)command;

@end

#pragma mark - Options

@interface MADCLIOptions : NSObject

- (instancetype)initWithValues:(NSDictionary<NSString *, NSArray<NSString *> *> *)values NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (readonly, copy, nonatomic) NSDictionary<NSString *, NSArray<NSString *> *> *values;

- (BOOL)hasOptionNamed:(NSString *)name;
- (nullable NSString *)stringForOptionNamed:(NSString *)name;
- (NSArray<NSString *> *)stringsForOptionNamed:(NSString *)name;
- (BOOL)boolForOptionNamed:(NSString *)name default:(BOOL)defaultValue;

/// Parses a non-negative integer, failing with E_USAGE outside [minimum, maximum].
- (nullable NSNumber *)integerForOptionNamed:(NSString *)name
									 minimum:(long long)minimum
									 maximum:(long long)maximum
									   error:(NSError * _Nullable * _Nullable)error;

@end

#pragma mark - Context

@interface MADCLIContext : NSObject

@property (copy, nonatomic) NSString *commandPath;			// canonical path, e.g. "credentials add"
@property (copy, nonatomic) NSArray<NSString *> *operands;
/// Trusted internal caller hook for verified-result delivery (R1.0D3B).  The
/// public executable never sets this; only a compiled engine caller that owns
/// a verified publication can supply one.  Nil keeps ordinary receipt reads.
@property (strong, nonatomic, nullable) id<MADCLIVerifiedDeliveryProviding> verifiedDeliveryProvider;
@property (strong, nonatomic) MADCLIOptions *options;
@property (nonatomic) BOOL jsonRequested;
@property (nonatomic) BOOL quiet;
@property (nonatomic) BOOL verbose;
@property (nonatomic) BOOL nonInteractive;
@property (nonatomic) BOOL color;
@property (copy, nonatomic, nullable) NSString *localeIdentifier;
@property (copy, nonatomic) NSString *workingDirectory;
@property (nonatomic) FILE *output;
@property (nonatomic) FILE *errorOutput;

- (instancetype)init;

/// Localized human text.  `fallback` is the invariant English message used when
/// no catalog is installed.
- (NSString *)localized:(nullable NSString *)messageId fallback:(NSString *)fallback, ... NS_FORMAT_FUNCTION(2, 3);
- (NSString *)localizedString:(nullable NSString *)messageId fallback:(NSString *)fallback arguments:(NSArray<NSString *> *)arguments;

- (void)writeText:(NSString *)text;
- (void)writeLine:(NSString *)line;
- (void)writeErrorLine:(NSString *)line;
- (void)writeData:(NSData *)data;
- (void)writeJSONObject:(NSDictionary *)object;

/// Resolves a path argument against the caller's shell directory.
- (NSString *)resolvePath:(NSString *)path;

@end

#pragma mark - Registry

typedef MADCLIOutcome * _Nullable (*MADCLICommandFunction)(MADCLIContext *context,
														   NSError * _Nullable * _Nullable error);

@interface MADCLIOptionSpec : NSObject
@property (copy, nonatomic) NSString *name;			// without the leading --
@property (nonatomic) BOOL takesValue;
@property (nonatomic) BOOL repeatable;
@property (copy, nonatomic, nullable) NSString *summary;
@property (copy, nonatomic, nullable) NSString *summaryId;
+ (instancetype)flag:(NSString *)name summary:(NSString *)summary;
+ (instancetype)value:(NSString *)name summary:(NSString *)summary;
+ (instancetype)repeatableValue:(NSString *)name summary:(NSString *)summary;

/// The JSON Schema type this option accepts.  The class knows the shared
/// option vocabulary (numeric limits, booleans), so help, the parser and the
/// contract cannot drift.
- (NSString *)contractValueType;
/// The closed set of accepted values, or nil when the value is open.
- (nullable NSArray<NSString *> *)contractEnumValues;
@end

/// Options every command accepts and the parser recognizes after the command
/// path.  Help, completion, capabilities and the contract derive them here.
FOUNDATION_EXPORT NSArray<MADCLIOptionSpec *> *MADCLIGlobalOptionSpecs(void);

@interface MADCLICommandSpec : NSObject
@property (copy, nonatomic) NSString *path;				// "credentials add"
@property (copy, nonatomic, nullable) NSString *canonicalPath; // aliases only
@property (copy, nonatomic) NSString *group;				// Run, Work with reports, Discover, Credentials, Automate
@property (copy, nonatomic) NSString *summary;
@property (copy, nonatomic, nullable) NSString *summaryId;
@property (copy, nonatomic, nullable) NSString *usage;	// operands and options after the path
@property (copy, nonatomic) NSArray<NSString *> *operandNames;
@property (nonatomic) NSUInteger minimumOperands;
@property (nonatomic) NSUInteger maximumOperands;
@property (copy, nonatomic) NSArray<MADCLIOptionSpec *> *options;
/// Options the parser requires for every successful invocation.
@property (copy, nonatomic) NSArray<NSString *> *requiredOptions;
@property (copy, nonatomic) NSArray<NSString *> *examples;
@property (copy, nonatomic, nullable) NSString *effect;	// offline, connect, execute, publish, cache, secret, create, session
@property (nonatomic) MADCLICommandFunction function;
@property (readonly, nonatomic) BOOL isAlias;
@end

@interface MADCLICommandRegistry : NSObject

+ (instancetype)sharedRegistry;

@property (readonly, copy, nonatomic) NSArray<MADCLICommandSpec *> *commands;

/// The longest command path matching the leading arguments.
- (nullable MADCLICommandSpec *)specForArguments:(NSArray<NSString *> *)arguments consumed:(NSUInteger *)consumed;
- (nullable MADCLICommandSpec *)specForPath:(NSString *)path;
- (void)registerSpec:(MADCLICommandSpec *)spec;
- (void)registerSpecs:(NSArray<MADCLICommandSpec *> *)specs;

/// The canonical command path for an alias, else the same path.
- (NSString *)canonicalPathForPath:(NSString *)path;

@end

/// Registration entry points, one per command module.
FOUNDATION_EXPORT void MADCLIRegisterDiscoveryCommands(MADCLICommandRegistry *registry);
FOUNDATION_EXPORT void MADCLIRegisterReportCommands(MADCLICommandRegistry *registry);
FOUNDATION_EXPORT void MADCLIRegisterQueryCommands(MADCLICommandRegistry *registry);
FOUNDATION_EXPORT void MADCLIRegisterCredentialCommands(MADCLICommandRegistry *registry);
FOUNDATION_EXPORT void MADCLIRegisterAuthoringCommands(MADCLICommandRegistry *registry);

#pragma mark - Diagnostics helpers

/// Converts an engine error to the typed CLI error, preserving MADQL codes,
/// phase and span.  Secrets are redacted from the message.
FOUNDATION_EXPORT MADCLICommandError *MADCLIErrorFromNSError(NSError * _Nullable error, NSString *fallbackCode);

/// Opens a binary output file by path, using the wide API on Windows so a
/// non-ASCII name is not interpreted in the active ANSI code page.
FOUNDATION_EXPORT FILE * _Nullable MADCLIOpenBinaryFile(NSString *path);
/// Creates a new binary output file exclusively (fails with errno EEXIST when
/// the path already exists).  Staging callers retry with a fresh name on
/// EEXIST and remove the returned staging file on failure.
FOUNDATION_EXPORT FILE * _Nullable MADCLIOpenExclusiveBinaryFile(NSString *path);

/// Serializes one UTF-8 JSON object followed by a single LF.
FOUNDATION_EXPORT NSData * _Nullable MADCLIJSONData(id object, NSError * _Nullable * _Nullable error);

/// The build identity dictionary shared with the legacy version handler, with
/// the Stage 1 additive members.
FOUNDATION_EXPORT NSDictionary *MADCLIExtendedVersionInfo(void);

/// The canonical usage error.
/// Test-only observation hook: when MAD_CLI_TEST_TRACE names a file, the
/// named event and source are appended to it.  It has no effect in an ordinary
/// invocation and never changes an operation's behavior.
FOUNDATION_EXPORT void MADCLITestTraceEvent(NSString *event, NSString * _Nullable sourceName);

/// Installs the CLI output layer's path-policy providers (the private stdout
/// spool location and atomic replace).  Every CLI entry point, including the
/// test-only verified-delivery harness, calls this before command handlers run.
FOUNDATION_EXPORT void MADCLIInstallOutputPathProviders(void);

FOUNDATION_EXPORT NSError *MADCLIUsageError(NSString *message);

/// A usage error whose human text is a localized catalog entry.  `fallback` is
/// the English text used when the catalog has no entry; `arguments` fills its
/// {0}, {1} placeholders.
FOUNDATION_EXPORT NSError *MADCLIUsageMessageError(NSString *messageId,
												   NSString *fallback,
												   NSArray<NSString *> *arguments);

/// The error's human text through the catalog when it carries a message ID.
FOUNDATION_EXPORT NSString *MADCLILocalizedErrorText(NSError *error);

NS_ASSUME_NONNULL_END

#endif
