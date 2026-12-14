//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLICompositionCommands.m
//  mad
//

#import "MADCLICompositionCommands.h"
#import "MADCLIAuthoringCommands.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIAuthoringSources.h"

#import <MAD/MADQLError.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqQueryLinks.h>
#import <MAD/RptqQueryLinks+Extras.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/MADQueryLinkType.h>
#import <MADFoundation/MADDataType.h>

@interface MADCLIComposeChild : NSObject
@property (copy, nonatomic) NSString *name;
@property (strong, nonatomic) RptqQuery *query;
@property (copy, nonatomic) NSDictionary<NSString *, RptqQueryField *> *fieldsByKey;
@property (copy, nonatomic) NSDictionary<NSString *, NSNumber *> *typeByKey;
@property (copy, nonatomic) NSArray<NSString *> *orderedKeys;
@end
@implementation MADCLIComposeChild
@end

static NSString *MADCLIComposeFieldKey(RptqQueryField *field) {
	if (field.outputKey.length > 0) return field.outputKey;
	return field.databaseSchemaField.name;
}

static MADCLIComposeChild *MADCLIComposeChildForQuery(NSString *name, RptqQuery *query) {
	MADCLIComposeChild *child = [[MADCLIComposeChild alloc] init];
	child.name = name;
	child.query = query;
	NSMutableDictionary<NSString *, RptqQueryField *> *fields = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *types = [NSMutableDictionary dictionary];
	NSMutableArray<NSString *> *ordered = [NSMutableArray array];
	if ([query isComposing]) {
		for (RptqQueryField *field in [query orderedOutputFieldsWithError: NULL] ?: @[]) {
			NSString *key = field.outputKey;
			if (key.length == 0) continue;
			fields[key] = field;
			types[key] = @(field.databaseSchemaField.dataType);
			[ordered addObject: key];
		}
	} else {
		for (RptqQueryTable *table in query.hasQueryTables) {
			NSArray<RptqQueryField *> *tableFields = [table.hasQueryFields.allObjects sortedArrayUsingComparator:
				^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				return [a.databaseSchemaField.name compare: b.databaseSchemaField.name];
			}];
			for (RptqQueryField *field in tableFields) {
				NSString *key = MADCLIComposeFieldKey(field);
				if (key.length == 0) continue;
				fields[key] = field;
				types[key] = @(field.databaseSchemaField.dataType);
				[ordered addObject: key];
			}
		}
	}
	child.fieldsByKey = fields;
	child.typeByKey = types;
	child.orderedKeys = ordered;
	return child;
}

static NSString *MADCLIComposeManifestDirectory(NSString *manifestPath) {
	return manifestPath.stringByDeletingLastPathComponent;
}

static NSString *MADCLIComposeResolve(NSString *path, NSString *manifestDirectory, MADCLIContext *context) {
	if (path.length == 0) return path;
	if ([path isAbsolutePath]) return path;
	if (manifestDirectory.length > 0) return [manifestDirectory stringByAppendingPathComponent: path];
	return [context resolvePath: path];
}

static NSDictionary *MADCLIComposeJSON(NSString *manifestPath, MADCLIContext *context, NSError **error) {
	id object = MADCLIStrictJSONObjectFromFile(manifestPath, error);
	if (object == nil) return nil;
	NSDictionary *manifest = object;
	if (![manifest[@"version"] isKindOfClass: [NSNumber class]] || [manifest[@"version"] integerValue] != 1) {
		if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED", @"The composition manifest version is not 1.", @"parse");
		return nil;
	}
	NSDictionary *inputs = manifest[@"inputs"];
	if (![inputs isKindOfClass: [NSDictionary class]] || inputs.count == 0) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The manifest needs a non-empty inputs object.", @"parse");
		return nil;
	}
	for (NSString *name in inputs) {
		if (![inputs[name] isKindOfClass: [NSString class]] || [inputs[name] length] == 0) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"The input '%@' needs a document path.", name], @"parse");
			return nil;
		}
	}
	return manifest;
}

/// Opens each input and returns its root query's outputs.  Nil with a
/// diagnostic entry when an input cannot be read.
static NSDictionary<NSString *, MADCLIComposeChild *> *MADCLIComposeLoadInputs(NSDictionary *manifest,
																			  NSString *manifestPath,
																			  MADCLIContext *context,
																			  NSMutableArray<NSDictionary *> *diagnostics) {
	NSMutableDictionary<NSString *, MADCLIComposeChild *> *children = [NSMutableDictionary dictionary];
	NSString *directory = MADCLIComposeManifestDirectory(manifestPath);
	NSDictionary *inputs = manifest[@"inputs"];
	for (NSString *name in inputs) {
		NSString *path = MADCLIComposeResolve(inputs[name], directory, context);
		NSError *error = nil;
		MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: path]
																				error: &error];
		if (document == nil || document.storeContext == nil) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"unreadable-input",
									   @"input": name,
									   @"message": error.localizedDescription ?: [NSString stringWithFormat:
										   @"The input '%@' could not be opened.", name] }];
			continue;
		}
		RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
		RptqQuery *root = model.rootQuery ?: model.defaultDatabase.defaultQuery;
		if (root == nil) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"no-root",
									   @"input": name, @"message": @"The input has no query to import." }];
			continue;
		}
		children[name] = MADCLIComposeChildForQuery(name, root);
	}
	return children;
}

static BOOL MADCLIComposeValidate(NSDictionary *manifest,
								  NSString *manifestPath,
								  MADCLIContext *context,
								  NSMutableArray<NSDictionary *> *diagnostics,
								  NSDictionary<NSString *, MADCLIComposeChild *> *children,
								  NSMutableArray<NSDictionary *> *nodes) {
	NSArray *nodeObjects = manifest[@"nodes"];
	if (![nodeObjects isKindOfClass: [NSArray class]] || nodeObjects.count == 0) {
		[diagnostics addObject: @{ @"severity": @"error", @"code": @"unfinished",
								   @"message": @"The manifest has no nodes; choose the inputs, keys and outputs first." }];
		return NO;
	}
	NSString *rootName = manifest[@"root"];
	if (![rootName isKindOfClass: [NSString class]] || rootName.length == 0) {
		[diagnostics addObject: @{ @"severity": @"error", @"code": @"unfinished",
								   @"message": @"The manifest has no root; name the final node." }];
		return NO;
	}
	NSMutableDictionary<NSString *, MADCLIComposeChild *> *available = [children mutableCopy];
	NSMutableSet<NSString *> *nodeNames = [NSMutableSet set];
	for (NSDictionary *node in nodeObjects) {
		if (![node isKindOfClass: [NSDictionary class]]) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"invalid-node",
									   @"message": @"A node must be an object." }];
			continue;
		}
		NSString *name = node[@"name"];
		if (![name isKindOfClass: [NSString class]] || name.length == 0) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"invalid-node",
									   @"message": @"A node needs a name." }];
			continue;
		}
		if (available[name] != nil || [nodeNames containsObject: name]) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"duplicate-name",
									   @"message": [NSString stringWithFormat: @"The name '%@' is already used.", name] }];
			continue;
		}
		[nodeNames addObject: name];
		NSString *leftName = node[@"left"];
		NSString *rightName = node[@"right"];
		MADCLIComposeChild *left = [leftName isKindOfClass: [NSString class]] ? available[leftName] : nil;
		MADCLIComposeChild *right = [rightName isKindOfClass: [NSString class]] ? available[rightName] : nil;
		if (left == nil || right == nil) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"unknown-input",
									   @"node": name,
									   @"message": [NSString stringWithFormat:
										   @"The node '%@' needs a left and a right input declared before it.", name] }];
			continue;
		}
		NSString *kind = node[@"kind"];
		if (kind != nil && (![kind isKindOfClass: [NSString class]] ||
							![@[ @"inner", @"left", @"right", @"full" ] containsObject: kind])) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"unknown-join",
									   @"node": name,
									   @"message": @"The join kind must be inner, left, right or full." }];
			continue;
		}
		NSArray *on = node[@"on"];
		if (![on isKindOfClass: [NSArray class]] || on.count == 0) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"missing-join",
									   @"node": name, @"message": @"The node needs at least one on entry." }];
			continue;
		}
		BOOL badJoin = NO;
		for (NSDictionary *condition in on) {
			if (![condition isKindOfClass: [NSDictionary class]]) { badJoin = YES; break; }
			NSString *leftKey = condition[@"leftKey"];
			NSString *rightKey = condition[@"rightKey"];
			if (![leftKey isKindOfClass: [NSString class]] || left.fieldsByKey[leftKey] == nil ||
				![rightKey isKindOfClass: [NSString class]] || right.fieldsByKey[rightKey] == nil) {
				[diagnostics addObject: @{ @"severity": @"error", @"code": @"unknown-key",
										   @"node": name,
										   @"message": [NSString stringWithFormat:
											   @"The join '%@.%@ = %@.%@' does not name two imported outputs.",
											   leftName, leftKey, rightName, rightKey] }];
				badJoin = YES;
				break;
			}
			NSNumber *leftType = left.typeByKey[leftKey];
			NSNumber *rightType = right.typeByKey[rightKey];
			if (leftType != nil && rightType != nil &&
				![leftType isEqualToNumber: rightType] &&
				!([leftType integerValue] == MADDataTypeNumber && [rightType integerValue] == MADDataTypeNumber)) {
				[diagnostics addObject: @{ @"severity": @"warning", @"code": @"join-type",
										   @"node": name,
										   @"message": [NSString stringWithFormat:
											   @"The join compares %@ to %@; the sources may coerce them differently.",
											   leftType, rightType] }];
			}
		}
		if (badJoin) continue;
		NSArray *outputs = node[@"outputs"];
		if (![outputs isKindOfClass: [NSArray class]] || outputs.count == 0) {
			[diagnostics addObject: @{ @"severity": @"error", @"code": @"missing-outputs",
									   @"node": name, @"message": @"The node needs at least one output." }];
			continue;
		}
		NSMutableDictionary<NSString *, RptqQueryField *> *fields = [NSMutableDictionary dictionary];
		NSMutableDictionary<NSString *, NSNumber *> *types = [NSMutableDictionary dictionary];
		NSMutableArray<NSString *> *ordered = [NSMutableArray array];
		NSMutableSet<NSString *> *keys = [NSMutableSet set];
		BOOL badOutput = NO;
		for (NSDictionary *output in outputs) {
			if (![output isKindOfClass: [NSDictionary class]]) { badOutput = YES; break; }
			NSString *inputName = output[@"input"];
			NSString *key = output[@"key"];
			NSString *alias = output[@"as"];
			MADCLIComposeChild *source = nil;
			if ([inputName isEqual: leftName]) source = left;
			else if ([inputName isEqual: rightName]) source = right;
			if (source == nil || ![key isKindOfClass: [NSString class]] || source.fieldsByKey[key] == nil ||
				![alias isKindOfClass: [NSString class]] || alias.length == 0) {
				[diagnostics addObject: @{ @"severity": @"error", @"code": @"unknown-output",
										   @"node": name,
										   @"message": [NSString stringWithFormat:
											   @"The output '%@' does not name an input and key of '%@'.", alias, name] }];
				badOutput = YES;
				break;
			}
			if ([keys containsObject: alias]) {
				[diagnostics addObject: @{ @"severity": @"error", @"code": @"duplicate-output",
										   @"node": name,
										   @"message": [NSString stringWithFormat: @"The output key '%@' is repeated.", alias] }];
				badOutput = YES;
				break;
			}
			[keys addObject: alias];
			// The field object exists only at build time; validation keeps the
			// name/type pair in a stub child for downstream nodes.
			[ordered addObject: alias];
			types[alias] = source.typeByKey[key] ?: @(MADDataTypeUnknown);
			fields[alias] = (id)[NSNull null];
		}
		if (badOutput) continue;
		MADCLIComposeChild *produced = [[MADCLIComposeChild alloc] init];
		produced.name = name;
		produced.orderedKeys = ordered;
		produced.typeByKey = types;
		produced.fieldsByKey = fields;
		available[name] = produced;
		[nodes addObject: node];
	}
	if (![nodeNames containsObject: rootName] ||
		(available[rootName].orderedKeys.count == 0)) {
		[diagnostics addObject: @{ @"severity": @"error", @"code": @"unknown-root",
								   @"message": [NSString stringWithFormat: @"ROOT names '%@', which is not a completed node.", rootName] }];
	}
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) return NO;
	}
	return YES;
}

static BOOL MADCLIComposeDiagnosticsAreClean(NSArray<NSDictionary *> *diagnostics) {
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) return NO;
	}
	return YES;
}

static MADCLIOutcome *MADCLIComposeDiagnosticsOutcome(NSArray<NSDictionary *> *diagnostics, NSString *command) {
	BOOL valid = YES;
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) valid = NO;
	}
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: @{ @"valid": @(valid),
																@"diagnostics": diagnostics }];
	if (!valid) {
		outcome.status = MADCLIExitStatusValidation;
		outcome.error = [MADCLICommandError errorWithCode: @"E_BINDING"
											  reason: @"composition_invalid"
											 message: diagnostics.firstObject[@"message"] ?: @"The composition manifest is not usable."
											   phase: command];
		outcome.body = @{ @"valid": @NO, @"diagnostics": diagnostics };
	}
	return outcome;
}

#pragma mark - init

MADCLIOutcome *MADCLIComposeInitCommand(MADCLIContext *context, NSError **error) {
	NSArray<NSString *> *inputs = [context.options stringsForOptionNamed: @"input"];
	if (inputs.count == 0) return MADCLIAuthoringUsageOutcome(@"compose init needs at least one --input NAME=DOC.");
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (outOption.length == 0) return MADCLIAuthoringUsageOutcome(@"compose init needs --out PATH.");
	NSMutableDictionary<NSString *, NSString *> *inputPaths = [NSMutableDictionary dictionary];
	for (NSString *entry in inputs) {
		NSRange equals = [entry rangeOfString: @"="];
		if (equals.location == NSNotFound || equals.location == 0 || equals.location + 1 >= entry.length) {
			return MADCLIAuthoringUsageOutcome([NSString stringWithFormat:
				@"--input needs NAME=DOC, not '%@'.", entry]);
		}
		NSString *name = [entry substringToIndex: equals.location];
		NSString *path = [entry substringFromIndex: equals.location + 1];
		if (inputPaths[name] != nil) {
			return MADCLIAuthoringUsageOutcome([NSString stringWithFormat: @"The input name '%@' is repeated.", name]);
		}
		inputPaths[name] = path;
	}
	NSMutableDictionary *candidates = [NSMutableDictionary dictionary];
	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	NSDictionary *manifest = @{ @"version": @1, @"inputs": inputPaths, @"nodes": @[], @"root": @"" };
	NSDictionary<NSString *, MADCLIComposeChild *> *children =
		MADCLIComposeLoadInputs(manifest, @"", context, diagnostics);
	for (NSString *name in children) {
		candidates[name] = children[name].orderedKeys;
	}
	if (diagnostics.count > 0) {
		MADCLIOutcome *failure = MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
			diagnostics.firstObject[@"message"] ?: @"An input could not be opened.", @"init"), @"E_INPUT", @"init");
		failure.body = @{ @"diagnostics": diagnostics };
		return failure;
	}
	NSDictionary *model = @{ @"version": @1, @"inputs": inputPaths, @"candidates": candidates,
							 @"nodes": @[], @"root": @"" };
	NSError *jsonError = nil;
	NSData *data = [NSJSONSerialization dataWithJSONObject: model
												   options: NSJSONWritingPrettyPrinted | MADCLIJSONSortedWritingOptions()
													 error: &jsonError];
	if (data == nil) {
		return MADCLIAuthoringFailureOutcome(jsonError, @"E_OUTPUT", @"output");
	}
	NSMutableData *line = [data mutableCopy];
	uint8_t newline = '\n';
	[line appendBytes: &newline length: 1];
	NSString *path = [context resolvePath: outOption];
	if (!MADCLIWriteArtifact(line, [NSURL fileURLWithPath: path], YES, &jsonError)) {
		return MADCLIAuthoringFailureOutcome(jsonError, @"E_OUTPUT", @"output");
	}
	return [MADCLIOutcome successWithBody: @{ @"path": path, @"bytes": @(line.length),
											  @"candidates": candidates }];
}

#pragma mark - check

MADCLIOutcome *MADCLIComposeCheckCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsageOutcome(@"compose check needs MANIFEST.");
	NSString *manifestPath = [context resolvePath: context.operands.firstObject];
	NSError *readError = nil;
	NSDictionary *manifest = MADCLIComposeJSON(manifestPath, context, &readError);
	if (manifest == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_INPUT", @"read");
	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	NSDictionary<NSString *, MADCLIComposeChild *> *children =
		MADCLIComposeLoadInputs(manifest, manifestPath, context, diagnostics);
	NSMutableArray<NSDictionary *> *nodes = [NSMutableArray array];
	BOOL valid = NO;
	if (children.count == [manifest[@"inputs"] count]) {
		valid = MADCLIComposeValidate(manifest, manifestPath, context, diagnostics, children, nodes);
	}
	MADCLIOutcome *outcome = MADCLIComposeDiagnosticsOutcome(diagnostics, @"check");
	if (valid) {
		outcome.body = @{ @"valid": @YES, @"diagnostics": diagnostics,
						  @"inputs": manifest[@"inputs"] ?: @{}, @"root": manifest[@"root"] ?: @"" };
	}
	return outcome;
}

#pragma mark - build

MADCLIOutcome *MADCLIComposeBuildCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsageOutcome(@"compose build needs MANIFEST.");
	NSString *manifestPath = [context resolvePath: context.operands.firstObject];
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (outOption.length == 0) return MADCLIAuthoringUsageOutcome(@"compose build needs --out NEW.");
	NSString *out = [context resolvePath: outOption];
	if ([[NSFileManager defaultManager] fileExistsAtPath: out]) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_CONFLICT",
			[NSString stringWithFormat: @"The destination '%@' already exists.", out], @"output"), @"E_CONFLICT", @"output");
	}
	NSError *readError = nil;
	NSDictionary *manifest = MADCLIComposeJSON(manifestPath, context, &readError);
	if (manifest == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_INPUT", @"read");
	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	NSDictionary<NSString *, MADCLIComposeChild *> *inputs =
		MADCLIComposeLoadInputs(manifest, manifestPath, context, diagnostics);
	NSMutableArray<NSDictionary *> *nodes = [NSMutableArray array];
	if (inputs.count != [manifest[@"inputs"] count] ||
		!MADCLIComposeValidate(manifest, manifestPath, context, diagnostics, inputs, nodes)) {
		MADCLIOutcome *outcome = MADCLIComposeDiagnosticsOutcome(diagnostics, @"build");
		return outcome;
	}

	NSString *parent = out.stringByDeletingLastPathComponent;
	NSString *temporary = [parent stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-compose-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporary];
	MADHeadlessDocument *destination = [MADHeadlessDocument createEmptyDocumentAtURL: temporaryURL error: &readError];
	if (destination == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_OUTPUT", @"create");
	RptqStoreContext *destinationContext = destination.storeContext;
	RptqDocument *destinationModel = [RptqDocument newDocumentReadFromManagedObjectContext: destinationContext];

	// Import each input's graph (queries, schemas and child layouts).
	NSMutableDictionary<NSString *, MADCLIComposeChild *> *available = [NSMutableDictionary dictionary];
	NSString *directory = MADCLIComposeManifestDirectory(manifestPath);
	for (NSString *name in manifest[@"inputs"]) {
		NSString *path = MADCLIComposeResolve(manifest[@"inputs"][name], directory, context);
		MADHeadlessDocument *source = [MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: path]
																			   error: &readError];
		if (source == nil || ![source.storeContext loadAllWithError: &readError]) {
			MADCLIOutcome *failure = MADCLIAuthoringFailureOutcome(readError, @"E_INPUT", @"import");
			failure.body = @{ @"diagnostics": diagnostics };
			return failure;
		}
		RptqQuery *imported = [destinationContext importQueryGraphFromContext: source.storeContext
														  relativePathBaseURL: [NSURL fileURLWithPath: path]
																		 error: &readError];
		if (imported == nil) {
			MADCLIOutcome *failure = MADCLIAuthoringFailureOutcome(readError, @"E_BINDING", @"import");
			failure.body = @{ @"diagnostics": diagnostics };
			return failure;
		}
		imported.name = name;
		available[name] = MADCLIComposeChildForQuery(name, imported);
	}

	for (NSDictionary *node in nodes) {
		NSString *name = node[@"name"];
		NSString *leftName = node[@"left"];
		NSString *rightName = node[@"right"];
		MADCLIComposeChild *left = available[leftName];
		MADCLIComposeChild *right = available[rightName];
		RptqQuery *query = (RptqQuery *)[destinationContext insertObjectForEntity: NSStringFromClass([RptqQuery class])
																	   identifier: 0];
		query.name = name;
		query.inDatabase = destinationModel.hasDatabaseSchemas.anyObject;
		NSMutableDictionary<NSString *, RptqQueryField *> *fieldsByKey = [NSMutableDictionary dictionary];
		NSMutableArray<RptqQueryTable *> *tables = [NSMutableArray array];
		for (NSArray *pair in @[ @[ @"left", left ], @[ @"right", right ] ]) {
			NSString *alias = pair[0];
			MADCLIComposeChild *child = pair[1];
			RptqQueryTable *table = (RptqQueryTable *)[destinationContext insertObjectForEntity:
				NSStringFromClass([RptqQueryTable class]) identifier: 0];
			table.inQuery = query;
			table.upstreamQuery = child.query;
			table.alias = alias;
			[query addHasQueryTablesObject: table];
			[tables addObject: table];
			for (NSString *key in child.orderedKeys) {
				RptqQueryField *childField = child.fieldsByKey[key];
				RptqQueryField *field = [RptqQueryField newQueryField: destinationContext];
				field.inQueryTable = table;
				field.databaseSchemaField = childField.databaseSchemaField;
				[table addHasQueryFieldsObject: field];
				fieldsByKey[[NSString stringWithFormat: @"%@.%@", alias, key]] = field;
			}
		}
		for (NSDictionary *condition in node[@"on"]) {
			RptqQueryField *leftField = fieldsByKey[[NSString stringWithFormat: @"left.%@", condition[@"leftKey"]]];
			RptqQueryField *rightField = fieldsByKey[[NSString stringWithFormat: @"right.%@", condition[@"rightKey"]]];
			if (leftField == nil || rightField == nil) continue;
			MADLinkType type = MADLinkTypeInnerJoin;
			NSString *kind = node[@"kind"];
			if ([kind isEqual: @"left"]) type = MADLinkTypeLeftOuterJoin;
			else if ([kind isEqual: @"right"]) type = MADLinkTypeRightOuterJoin;
			else if ([kind isEqual: @"full"]) type = MADLinkTypeFullOuterJoin;
			RptqQueryLinks *link = [RptqQueryLinks newQueryLinksWithLeftField: leftField
																  rightField: rightField
																	joinType: type
														managedObjectContext: destinationContext];
			link.inQuery = query;
			[query addHasQueryLinksObject: link];
		}
		NSMutableDictionary<NSString *, RptqQueryField *> *outputs = [NSMutableDictionary dictionary];
		NSMutableArray<NSString *> *ordered = [NSMutableArray array];
		int64_t outputIndex = 0;
		for (NSDictionary *output in node[@"outputs"]) {
			NSString *inputName = output[@"input"];
			NSString *alias = [inputName isEqual: leftName] ? @"left" : @"right";
			RptqQueryField *field = fieldsByKey[[NSString stringWithFormat: @"%@.%@", alias, output[@"key"]]];
			if (field == nil) continue;
			field.outputKey = output[@"as"];
			field.outputIndex = outputIndex++;
			outputs[field.outputKey] = field;
			[ordered addObject: field.outputKey];
		}
		MADCLIComposeChild *produced = [[MADCLIComposeChild alloc] init];
		produced.name = name;
		produced.query = query;
		produced.fieldsByKey = outputs;
		produced.orderedKeys = ordered;
		NSMutableDictionary<NSString *, NSNumber *> *types = [NSMutableDictionary dictionary];
		for (NSString *key in outputs) types[key] = @(outputs[key].databaseSchemaField.dataType);
		produced.typeByKey = types;
		available[name] = produced;
		[RptqDocumentSection createStructuralSectionsForQuery: query managedObjectContext: destinationContext];
	}

	MADCLIComposeChild *root = available[manifest[@"root"]];
	destinationModel.rootQuery = root.query;
	NSError *graphError = nil;
	if (![destinationModel validateCompositionGraphWithError: &graphError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		return MADCLIAuthoringFailureOutcome(graphError, @"E_BINDING", @"build");
	}
	if (![destination writeToURL: temporaryURL reproducible: NO error: &readError]) {
		return MADCLIAuthoringFailureOutcome(readError, @"E_OUTPUT", @"output");
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_OUTPUT",
			@"The built document could not be read back.", @"output"), @"E_OUTPUT", @"output");
	}
	if (!MADCLIWriteArtifact(bytes, [NSURL fileURLWithPath: out], YES, &readError)) {
		return MADCLIAuthoringFailureOutcome(readError, @"E_OUTPUT", @"output");
	}
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"built %@ (%lu bytes, %lu imported document%@)",
							 out, (unsigned long)bytes.length, (unsigned long)[manifest[@"inputs"] count],
							 [manifest[@"inputs"] count] == 1 ? @"" : @"s"]];
	}
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": @(bytes.length),
											  @"inputs": manifest[@"inputs"], @"root": manifest[@"root"] }];
}
