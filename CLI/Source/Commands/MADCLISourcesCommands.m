//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLISourcesCommands.m
//  mad
//

#import "MADCLISourcesCommands.h"
#import "MADCLIAuthoringCommands.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIAuthoringSources.h"
#import "MADCLISourceSnapshot.h"
#import "MADCLISourceMigration.h"

#include <math.h>
#include <string.h>
#import "MADCLICredentialSupport.h"

#import <MAD/MADQLError.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqDocumentElementLabelLink.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADEndpointDescriptor.h>
#import <MADFoundation/MADSHA256.h>

#pragma mark - Selection

@interface MADCLISourcesSelection : NSObject
@property (strong, nonatomic) RptqQuery *leaf;
@property (strong, nonatomic) RptqDatabase *database;
@property (copy, nonatomic) NSString *logicalName;
@property (strong, nonatomic) MADQLSourceDescriptor *descriptor;
@end
@implementation MADCLISourcesSelection
@end

static NSArray<RptqQuery *> *MADCLISourcesLeaves(RptqDocument *model) {
	NSMutableArray<RptqQuery *> *leaves = [NSMutableArray array];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if (![query isComposing]) [leaves addObject: query];
		}
	}
	[leaves sortUsingComparator: ^NSComparisonResult(RptqQuery *a, RptqQuery *b) {
		return [@(a.identifier) compare: @(b.identifier)];
	}];
	return leaves;
}

static NSString *MADCLISourcesLogicalName(RptqQuery *leaf, RptqDocument *model, NSArray<RptqQuery *> *leaves,
										  NSString *documentBase) {
	if (model.rootQuery == nil && leaves.count == 1) return documentBase;
	if (leaf.name.length > 0) return leaf.name;
	return [NSString stringWithFormat: @"source%lld", (long long)leaf.identifier];
}

static MADCLISourcesSelection *MADCLISourcesSelect(RptqDocument *model,
												   NSURL *documentURL,
												   NSString *sourceKey,
												   NSError **error) {
	NSArray<RptqQuery *> *leaves = MADCLISourcesLeaves(model);
	if (leaves.count == 0) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The document has no physical source.", @"select");
		return nil;
	}
	NSString *base = documentURL.lastPathComponent.stringByDeletingPathExtension;
	RptqQuery *selected = nil;
	if (sourceKey.length == 0) {
		if (leaves.count > 1) {
			if (error) *error = MADCLIAuthoringError(@"E_USAGE",
			@"The document has several sources; name one with --source.", @"select");
			return nil;
		}
		selected = leaves.firstObject;
	} else {
		for (RptqQuery *leaf in leaves) {
			NSString *name = MADCLISourcesLogicalName(leaf, model, leaves, base);
			if ([sourceKey isEqualToString: name] ||
				[sourceKey isEqualToString: [NSString stringWithFormat: @"%lld", (long long)leaf.identifier]]) {
				selected = leaf;
				break;
			}
		}
		if (selected == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"No source named '%@'.", sourceKey], @"select");
			return nil;
		}
	}
	MADCLISourcesSelection *selection = [[MADCLISourcesSelection alloc] init];
	selection.leaf = selected;
	selection.database = selected.inDatabase;
	selection.logicalName = MADCLISourcesLogicalName(selected, model, leaves, base);
	selection.descriptor = MADCLISourceDescriptorForDatabase(selection.logicalName, selection.database, documentURL, error);
	if (selection.descriptor == nil) return nil;
	return selection;
}

static NSDictionary<NSString *, MADQLSourceDescriptor *> *MADCLISourcesDocumentDescriptors(MADHeadlessDocument *document,
																						  NSError **error) {
	return MADCLISourceDescriptorsForDocument(document, error);
}

static NSDictionary<NSString *, MADCredential *> *MADCLISourcesCredentials(MADCLIContext *context,
																		  NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
																		  NSString *canonicalPath,
																		  NSError **error) {
	MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
	request.kind = MADCLICredentialContextKindSourcesFile;
	request.canonicalPath = canonicalPath ?: @"/";
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *passwordSources = [NSMutableDictionary dictionary];
	for (NSString *name in sources) {
		if (sources[name].requiresCredentials) passwordSources[name] = sources[name];
	}
	request.sources = passwordSources;
	if (!MADCLIApplyAuthOptions(context, request, error)) return nil;
	if (passwordSources.count == 0) return @{};
	return MADCLIResolveSourceCredentials(context, request, error);
}

#pragma mark - Compare

static NSString *MADCLISourcesTableName(MADCLISnapshotTable *table) {
	return table.name.lastObject ?: table.displayName;
}

static NSArray<NSString *> *MADCLISourcesStoredTableNames(RptqQuery *leaf) {
	NSMutableArray<NSString *> *names = [NSMutableArray array];
	for (RptqQueryTable *table in leaf.hasQueryTables) {
		[names addObject: table.databaseSchemaTable.name ?: @""];
	}
	[names sortUsingSelector: @selector(compare:)];
	return names;
}

static NSArray<RptqQueryTable *> *MADCLISourcesOrderedTables(RptqQuery *leaf) {
	return [leaf.hasQueryTables.allObjects sortedArrayUsingComparator: ^NSComparisonResult(RptqQueryTable *a,
																						  RptqQueryTable *b) {
		NSComparisonResult ordered = [@(a.dropIndex) compare: @(b.dropIndex)];
		return ordered != NSOrderedSame ? ordered : [@(a.identifier) compare: @(b.identifier)];
	}];
}

/// A table change: every occurrence of a stored table against the captured
/// catalog.  A renamed table is unresolved until `to` names a captured table.
static NSMutableDictionary *MADCLISourcesTableChange(RptqQueryTable *queryTable, NSUInteger occurrence,
													 MADCLISourceSnapshot *snapshot) {
	MADCLISnapshotTable *captured = [snapshot tableNamed: @[ queryTable.databaseSchemaTable.name ?: @"" ]];
	NSMutableArray *fieldChanges = [NSMutableArray array];
	NSMutableSet<NSString *> *capturedNames = [NSMutableSet set];
	if (captured != nil) for (MADCLISnapshotField *field in captured.fields) [capturedNames addObject: field.name];
	for (RptqDatabaseSchemaField *field in [queryTable.databaseSchemaTable.hasFields.array sortedArrayUsingComparator:
		^NSComparisonResult(RptqDatabaseSchemaField *a, RptqDatabaseSchemaField *b) {
		return [a.name compare: b.name];
	}]) {
		MADCLISnapshotField *target = [captured fieldNamed: field.name];
		if (target == nil) {
			NSMutableArray *candidates = [NSMutableArray array];
			if (captured != nil) {
				for (MADCLISnapshotField *candidate in captured.fields) {
					if ([capturedNames containsObject: candidate.name] == NO) continue;
					if (candidate.dataType == field.dataType) {
						[candidates addObject: candidate.name];
					}
				}
			}
			[fieldChanges addObject: @{ @"from": field.name ?: @"", @"to": [NSNull null],
										@"decision": @"unresolved", @"candidates": candidates }];
			continue;
		}
		if (target.dataType != field.dataType || target.scale != field.decimals) {
			[fieldChanges addObject: @{ @"from": field.name ?: @"", @"to": field.name ?: @"",
										@"decision": @"unresolved",
										@"change": @"type",
										@"before": @{ @"type": MADCLIStableDataTypeName(field.dataType),
													  @"scale": @(field.decimals) },
										@"after": @{ @"type": target.typeName, @"scale": @(target.scale) } }];
		}
	}
	if (captured != nil) {
		NSMutableSet<NSString *> *storedNames = [NSMutableSet set];
		for (RptqDatabaseSchemaField *field in queryTable.databaseSchemaTable.hasFields) {
			[storedNames addObject: field.name];
		}
		for (MADCLISnapshotField *field in captured.fields) {
			if (![storedNames containsObject: field.name]) {
				[fieldChanges addObject: @{ @"from": [NSNull null], @"to": field.name,
											@"decision": @"add" }];
			}
		}
	}
	NSMutableDictionary *change = [@{
		@"occurrence": @(occurrence),
		@"from": @[ queryTable.databaseSchemaTable.name ?: @"" ],
		@"to": captured != nil ? @[ MADCLISourcesTableName(captured) ] : [NSNull null],
		@"fields": fieldChanges,
	} mutableCopy];
	if (captured == nil) {
		NSMutableArray *candidates = [NSMutableArray array];
		for (MADCLISnapshotTable *table in snapshot.tables) {
			[candidates addObject: MADCLISourcesTableName(table)];
		}
		change[@"candidates"] = candidates;
	}
	return change;
}

static BOOL MADCLISourcesIntegerValue(id value, long long *result) {
	if (![value isKindOfClass: [NSNumber class]]) return NO;
	NSNumber *number = (NSNumber *)value;
	const char *type = number.objCType;
	if (type != NULL && (strcmp(type, @encode(BOOL)) == 0 || strcmp(type, "c") == 0 ||
						 strcmp(type, "C") == 0 || strcmp(type, "B") == 0)) return NO;
	double d = number.doubleValue;
	if (!isfinite(d) || d != floor(d) || d < -9007199254740991.0 || d > 9007199254740991.0) return NO;
	if (result) *result = number.longLongValue;
	return YES;
}

static BOOL MADCLISourcesPlanReady(NSArray<NSDictionary *> *changes) {
	for (NSDictionary *change in changes) {
		if (change[@"to"] == [NSNull null] || change[@"to"] == nil) return NO;
		for (NSDictionary *field in change[@"fields"] ?: @[]) {
			NSString *decision = field[@"decision"];
			if (![decision isKindOfClass: [NSString class]]) return NO;
			if ([decision isEqual: @"unresolved"]) return NO;
		}
	}
	return YES;
}

static BOOL MADCLISourcesDiagnosticIsUnsupported(NSDictionary *diagnostic) {
	NSString *code = diagnostic[@"code"];
	if (![code isKindOfClass: [NSString class]]) return NO;
	return [code hasPrefix: @"unsupported"] || [code hasPrefix: @"dangling"] ||
		[code hasPrefix: @"ambiguous-reference"];
}

static NSString *MADCLISourcesDiagnosticErrorCode(NSArray<NSDictionary *> *diagnostics) {
	for (NSDictionary *diagnostic in diagnostics) {
		if (![diagnostic[@"severity"] isEqual: @"error"]) continue;
		return MADCLISourcesDiagnosticIsUnsupported(diagnostic) ? @"E_UNSUPPORTED" : @"E_BINDING";
	}
	return @"E_BINDING";
}

static NSArray<NSDictionary *> *MADCLISourcesPlanDiagnostics(NSDictionary *plan,
															 MADCLISourceSnapshot *snapshot,
															 RptqDocument *model,
															 NSString *documentDigest,
															 NSString *snapshotDigest,
															 NSString *bindingsDigest,
															 NSMutableArray<MADCLISourceMigration *> * _Nullable migrationsOut) {
	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	void (^issue)(NSString *, NSString *) = ^(NSString *code, NSString *message) {
		[diagnostics addObject: @{ @"severity": @"error", @"code": code, @"message": message }];
	};
	if (![plan[@"version"] isKindOfClass: [NSNumber class]] || [plan[@"version"] integerValue] != 1) {
		issue(@"unsupported-version", @"The change plan version is not 1.");
		return diagnostics;
	}
	if (![plan[@"documentSha256"] isKindOfClass: [NSString class]] ||
		![plan[@"documentSha256"] isEqualToString: documentDigest]) {
		issue(@"stale-document", @"The plan was generated from different document bytes.");
	}
	if (![plan[@"snapshotSha256"] isKindOfClass: [NSString class]] ||
		![plan[@"snapshotSha256"] isEqualToString: snapshotDigest]) {
		issue(@"stale-snapshot", @"The plan names a different snapshot.");
	}
	if (plan[@"bindingsSha256"] != nil && ![plan[@"bindingsSha256"] isEqual: [NSNull null]]) {
		if (![plan[@"bindingsSha256"] isEqualToString: bindingsDigest]) {
			issue(@"stale-bindings", @"The plan names different bindings bytes.");
		}
	}
	NSArray *changes = plan[@"changes"];
	if (![changes isKindOfClass: [NSArray class]] || changes.count == 0) {
		issue(@"missing-changes", @"The plan has no changes array.");
		return diagnostics;
	}
	for (NSDictionary *change in changes) {
		if (![change isKindOfClass: [NSDictionary class]]) {
			issue(@"missing-tables", @"A change has no tables array.");
			continue;
		}
		id changeBindings = change[@"bindingsSha256"];
		if (changeBindings != nil && changeBindings != [NSNull null]) {
			if (![changeBindings isKindOfClass: [NSString class]] || bindingsDigest == nil ||
				![changeBindings isEqualToString: bindingsDigest]) {
				issue(@"stale-bindings", @"The plan names bindings bytes that are missing or differ from the supplied --bindings file.");
			}
		}
		id target = change[@"target"];
		if (target != nil && target != [NSNull null] && ![target isKindOfClass: [NSString class]]) {
			issue(@"invalid-target", @"A change target must be a source name or null.");
		} else if (target != nil && target != [NSNull null] && bindingsDigest == nil) {
			issue(@"stale-bindings", @"The plan names a target binding, but no --bindings file was supplied.");
		}
		NSNumber *leafID = change[@"leaf"];
		long long leafValue = 0;
		if (!MADCLISourcesIntegerValue(leafID, &leafValue) || leafValue <= 0) {
			issue(@"unknown-leaf", [NSString stringWithFormat: @"The plan names an invalid leaf %@.", leafID]);
			continue;
		}
		RptqQuery *leaf = (RptqQuery *)[model.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																identifier: leafValue];
		if (leaf == nil || [leaf isComposing]) {
			issue(@"unknown-leaf", [NSString stringWithFormat: @"The plan names an unknown leaf %@.", leafID]);
			continue;
		}
		NSArray<RptqQueryTable *> *tables = MADCLISourcesOrderedTables(leaf);
		NSArray *tableChanges = change[@"tables"];
		if (![tableChanges isKindOfClass: [NSArray class]]) {
			issue(@"missing-tables", @"A change has no tables array.");
			continue;
		}
		NSUInteger errorsBefore = diagnostics.count;
		NSMutableSet<NSNumber *> *covered = [NSMutableSet set];
		for (NSDictionary *tableChange in tableChanges) {
			if (![tableChange isKindOfClass: [NSDictionary class]]) {
				issue(@"wrong-from", @"A table change is not an object.");
				continue;
			}
			id occurrenceObject = tableChange[@"occurrence"];
			long long occurrenceValue = 0;
			if (!MADCLISourcesIntegerValue(occurrenceObject, &occurrenceValue) ||
				occurrenceValue < 1 || (unsigned long long)occurrenceValue > tables.count) {
				issue(@"unknown-occurrence", @"A table occurrence is outside the leaf's inputs.");
				continue;
			}
			NSNumber *occurrence = @(occurrenceValue);
			[covered addObject: occurrence];
			RptqQueryTable *queryTable = tables[(NSUInteger)occurrenceValue - 1];
			NSArray *from = tableChange[@"from"];
			if (![from isKindOfClass: [NSArray class]] || from.count == 0 ||
				![from.lastObject isEqual: queryTable.databaseSchemaTable.name]) {
				issue(@"wrong-from", @"A table change does not name the stored table at that occurrence.");
			}
			NSArray *to = tableChange[@"to"];
			if (![to isKindOfClass: [NSArray class]] || to.count == 0) {
				issue(@"unresolved-table", @"A table change has no target; every occurrence needs a reviewed table.");
				continue;
			}
			MADCLISnapshotTable *target = [snapshot tableNamed: to];
			if (target == nil) {
				issue(@"unknown-table", [NSString stringWithFormat: @"The snapshot has no table '%@'.",
										 [to componentsJoinedByString: @"."]]);
				continue;
			}
		}
		// A renamed table with two occurrences must be reviewed twice.
		NSMutableDictionary<NSString *, NSNumber *> *occurrencesByTable = [NSMutableDictionary dictionary];
		for (NSUInteger i = 0; i < tables.count; i++) {
			NSString *name = tables[i].databaseSchemaTable.name ?: @"";
			occurrencesByTable[name] = @(occurrencesByTable[name].integerValue + 1);
		}
		for (NSString *name in occurrencesByTable) {
			if (occurrencesByTable[name].integerValue > 1) {
				NSUInteger coveredCount = 0;
				for (NSDictionary *tableChange in tableChanges) {
					NSArray *from = [tableChange isKindOfClass: [NSDictionary class]] ? tableChange[@"from"] : nil;
					if ([from isKindOfClass: [NSArray class]] && [from.lastObject isEqual: name]) coveredCount++;
				}
				if (coveredCount < occurrencesByTable[name].integerValue) {
					issue(@"missing-occurrence", [NSString stringWithFormat:
						@"The table '%@' has %@ occurrences; each needs its own reviewed change.",
						name, occurrencesByTable[name]]);
				}
			}
		}
		if (diagnostics.count > errorsBefore) continue;
		MADCLISourceMigration *migration = [MADCLISourceMigration migrationForModel: model
																			  leaf: leaf
																			change: change
																		  snapshot: snapshot];
		if (migrationsOut != nil) [migrationsOut addObject: migration];
		[diagnostics addObjectsFromArray: migration.diagnostics];
	}
	return diagnostics;
}

#pragma mark - capture

MADCLIOutcome *MADCLISourcesCaptureCommand(MADCLIContext *context, NSError **error) {
	NSString *docPath = context.operands.firstObject;
	NSString *bindingsPath = [context.options stringForOptionNamed: @"bindings"];
	if ((docPath.length > 0) == (bindingsPath.length > 0)) {
		return MADCLIAuthoringUsageOutcome(@"sources capture needs exactly one of DOC or --bindings FILE.");
	}
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (outOption.length == 0) return MADCLIAuthoringUsageOutcome(@"sources capture needs --out PATH.");
	NSString *sourceKey = [context.options stringForOptionNamed: @"source"];
	MADQLSourceDescriptor *descriptor = nil;
	NSString *canonicalPath = nil;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources = nil;
	if (docPath.length > 0) {
		NSString *path = [context resolvePath: docPath];
		MADCLIOutcome *failure = nil;
		MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: path], &failure);
		if (document == nil) return failure;
		RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
		MADCLISourcesSelection *selection = MADCLISourcesSelect(model, document.fileURL, sourceKey, error);
		if (selection == nil) return MADCLIAuthoringFailureOutcome(error ? *error : nil, @"E_INPUT", @"select");
		descriptor = selection.descriptor;
		sources = @{ selection.logicalName: descriptor };
		canonicalPath = path;
	} else {
		NSError *bindingsError = nil;
		MADCLIBindingsSet *bindings = [MADCLIBindingsSet bindingsWithPath: [context resolvePath: bindingsPath]
																 document: nil
																	error: &bindingsError];
		if (bindings == nil) return MADCLIAuthoringFailureOutcome(bindingsError, @"E_BINDING", @"bind");
		if (sourceKey.length == 0) {
			if (bindings.sources.count != 1) {
				return MADCLIAuthoringUsageOutcome(@"The bindings file has several sources; name one with --source.");
			}
			sourceKey = bindings.sources.allKeys.firstObject;
		}
		descriptor = bindings.sources[sourceKey];
		if (descriptor == nil) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The bindings file has no source '%@'.", sourceKey], @"bind"),
				@"E_BINDING", @"bind");
		}
		sources = @{ sourceKey: descriptor };
		canonicalPath = bindings.path;
	}
	NSDictionary<NSString *, MADCredential *> *credentials = MADCLISourcesCredentials(context, sources, canonicalPath, error);
	if (credentials == nil) return MADCLIAuthoringFailureOutcome(error ? *error : nil, @"E_CREDENTIAL", @"bind");
	NSError *captureError = nil;
	MADCLISourceSnapshot *snapshot = MADCLICaptureSnapshot(descriptor, credentials[descriptor.logicalName], &captureError);
	if (snapshot == nil) return MADCLIAuthoringFailureOutcome(captureError, @"E_SOURCE", @"capture");
	NSData *data = MADCLIJSONLine(snapshot.JSONObject, &captureError);
	if (data == nil) return MADCLIAuthoringFailureOutcome(captureError, @"E_OUTPUT", @"output");
	NSString *out = [context resolvePath: outOption];
	if (!MADCLIWriteArtifact(data, [NSURL fileURLWithPath: out], YES, &captureError)) {
		return MADCLIAuthoringFailureOutcome(captureError, @"E_OUTPUT", @"output");
	}
	NSMutableArray *tables = [NSMutableArray array];
	for (MADCLISnapshotTable *table in snapshot.tables) {
		[tables addObject: @{ @"name": table.name, @"fields": @(table.fields.count) }];
	}
	return [MADCLIOutcome successWithBody: @{
		@"path": out, @"bytes": @(data.length),
		@"source": descriptor.logicalName, @"driver": descriptor.driverToken,
		@"endpointSha256": snapshot.endpointSha256 ?: @"",
		@"tables": tables, @"complete": @(snapshot.complete),
		@"constraintsCaptured": @(snapshot.constraintsCaptured),
	}];
}

#pragma mark - compare

MADCLIOutcome *MADCLISourcesCompareCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsageOutcome(@"sources compare needs DOC.");
	NSString *snapshotOption = [context.options stringForOptionNamed: @"snapshot"];
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (snapshotOption.length == 0 || outOption.length == 0) {
		return MADCLIAuthoringUsageOutcome(@"sources compare needs --snapshot FILE and --out PATH.");
	}
	NSString *documentPath = [context resolvePath: context.operands.firstObject];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
	if (document == nil) return failure;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSString *sourceKey = [context.options stringForOptionNamed: @"source"];
	MADCLISourcesSelection *selection = MADCLISourcesSelect(model, document.fileURL, sourceKey, error);
	if (selection == nil) return MADCLIAuthoringFailureOutcome(error ? *error : nil, @"E_INPUT", @"select");
	NSString *snapshotPath = [context resolvePath: snapshotOption];
	NSData *snapshotData = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: snapshotPath] options: 0 error: NULL];
	if (snapshotData == nil) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_INPUT",
			[NSString stringWithFormat: @"The snapshot '%@' could not be read.", snapshotOption], @"snapshot"),
			@"E_INPUT", @"snapshot");
	}
	MADCLISourceSnapshot *snapshot = MADCLISnapshotFromData(snapshotData, error);
	if (snapshot == nil) return MADCLIAuthoringFailureOutcome(error ? *error : nil, @"E_INPUT", @"snapshot");
	NSString *targetKey = [context.options stringForOptionNamed: @"target"];
	NSString *bindingsPath = [context.options stringForOptionNamed: @"bindings"];
	if ((targetKey.length > 0) != (bindingsPath.length > 0)) {
		return MADCLIAuthoringUsageOutcome(@"--target and --bindings are used together, or neither is.");
	}
	MADQLSourceDescriptor *targetDescriptor = nil;
	NSString *bindingsDigest = nil;
	if (targetKey.length > 0) {
		NSError *bindingsError = nil;
		MADCLIBindingsSet *bindings = [MADCLIBindingsSet bindingsWithPath: [context resolvePath: bindingsPath]
																 document: document
																	error: &bindingsError];
		if (bindings == nil) return MADCLIAuthoringFailureOutcome(bindingsError, @"E_BINDING", @"bind");
		targetDescriptor = bindings.sources[targetKey];
		if (targetDescriptor == nil) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The bindings file has no source '%@'.", targetKey], @"bind"),
				@"E_BINDING", @"bind");
		}
		bindingsDigest = MADCLIFileDigest([NSURL fileURLWithPath: bindings.path]);
	}
	MADQLSourceDescriptor *authorized = targetDescriptor ?: selection.descriptor;
	MADEndpointDescriptor *authorizedEndpoint = MADCLIEndpointForSource(authorized, NULL);
	if (authorizedEndpoint == nil ||
		![authorizedEndpoint.endpointSHA256 isEqualToString: snapshot.endpointSha256]) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_CREDENTIAL",
			[NSString stringWithFormat:
			 @"The snapshot was captured at %@, not at the %@ endpoint this migration targets.",
			 snapshot.endpointSha256, authorized.logicalName], @"snapshot"),
			@"E_CREDENTIAL", @"snapshot");
	}
	NSArray<RptqQueryTable *> *tables = MADCLISourcesOrderedTables(selection.leaf);
	NSMutableArray<NSDictionary *> *tableChanges = [NSMutableArray array];
	for (NSUInteger i = 0; i < tables.count; i++) {
		NSMutableDictionary *change = MADCLISourcesTableChange(tables[i], i + 1, snapshot);
		BOOL hasChange = change[@"to"] == [NSNull null] || change[@"to"] == nil ||
			![change[@"to"][0] isEqual: tables[i].databaseSchemaTable.name] ||
			[change[@"fields"] count] > 0;
		if (hasChange) [tableChanges addObject: change];
	}
	NSString *documentDigest = MADCLIFileDigest([NSURL fileURLWithPath: documentPath]);
	NSString *snapshotDigest = MADCLIFileDigest([NSURL fileURLWithPath: snapshotPath]);
	NSMutableDictionary *changeObject = [@{
		@"leaf": @(selection.leaf.identifier),
		@"target": targetKey.length > 0 ? targetKey : [NSNull null],
		@"bindingsSha256": bindingsDigest ?: [NSNull null],
		@"snapshotSha256": snapshotDigest ?: @"",
		@"tables": tableChanges,
	} mutableCopy];
	MADCLISourceMigration *preflight = [MADCLISourceMigration migrationForModel: model
																		  leaf: selection.leaf
																		change: changeObject
																	  snapshot: snapshot];
	NSMutableDictionary *plan = [@{
		@"version": @1,
		@"documentSha256": documentDigest ?: @"",
		@"snapshotSha256": snapshotDigest ?: @"",
		@"changes": @[ changeObject ],
	} mutableCopy];
	BOOL planReady = MADCLISourcesPlanReady(tableChanges) && !preflight.hasErrors;
	plan[@"ready"] = planReady ? @YES : @NO;
	if (preflight.diagnostics.count > 0) plan[@"diagnostics"] = preflight.diagnostics;
	NSError *writeError = nil;
	NSData *data = MADCLIJSONLine(plan, &writeError);
	if (data == nil) return MADCLIAuthoringFailureOutcome(writeError, @"E_OUTPUT", @"output");
	NSString *out = [context resolvePath: outOption];
	if (!MADCLIWriteArtifact(data, [NSURL fileURLWithPath: out], YES, &writeError)) {
		return MADCLIAuthoringFailureOutcome(writeError, @"E_OUTPUT", @"output");
	}
	NSUInteger unresolved = 0;
	for (NSDictionary *change in tableChanges) {
		if (change[@"to"] == [NSNull null]) unresolved++;
		for (NSDictionary *field in change[@"fields"]) {
			if ([field[@"decision"] isEqual: @"unresolved"]) unresolved++;
		}
	}
	NSMutableDictionary *body = [@{ @"path": out, @"bytes": @(data.length),
									@"ready": plan[@"ready"], @"changes": @(tableChanges.count),
									@"unresolved": @(unresolved),
									@"source": selection.logicalName } mutableCopy];
	if (preflight.diagnostics.count > 0) body[@"diagnostics"] = preflight.diagnostics;
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"%@ · %lu table change%@ · %lu unresolved",
							 [plan[@"ready"] boolValue] ? @"ready" : @"review needed",
							 (unsigned long)tableChanges.count, tableChanges.count == 1 ? @"" : @"s",
							 (unsigned long)unresolved]];
	}
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - check

MADCLIOutcome *MADCLISourcesCheckCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsageOutcome(@"sources check needs PLAN.");
	NSString *against = [context.options stringForOptionNamed: @"against"];
	NSString *snapshotOption = [context.options stringForOptionNamed: @"snapshot"];
	if (against.length == 0 || snapshotOption.length == 0) {
		return MADCLIAuthoringUsageOutcome(@"sources check needs --against DOC and --snapshot FILE.");
	}
	NSError *readError = nil;
	NSDictionary *plan = MADCLIStrictJSONObjectFromFile([context resolvePath: context.operands.firstObject], &readError);
	if (plan == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_INPUT", @"read");
	NSString *documentPath = [context resolvePath: against];
	NSData *snapshotData = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: [context resolvePath: snapshotOption]] options: 0 error: NULL];
	MADCLISourceSnapshot *snapshot = snapshotData != nil ? MADCLISnapshotFromData(snapshotData, &readError) : nil;
	if (snapshot == nil) {
		return MADCLIAuthoringFailureOutcome(readError ?: MADCLIAuthoringError(@"E_INPUT",
			@"The snapshot could not be read.", @"snapshot"), @"E_INPUT", @"snapshot");
	}
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
	if (document == nil) return failure;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSString *bindingsDigest = nil;
	NSString *bindingsPath = [context.options stringForOptionNamed: @"bindings"];
	if (bindingsPath.length > 0) {
		bindingsDigest = MADCLIFileDigest([NSURL fileURLWithPath: [context resolvePath: bindingsPath]]);
	}
	NSString *snapshotDigest = MADCLIFileDigest([NSURL fileURLWithPath: [context resolvePath: snapshotOption]]);
	NSString *documentDigest = MADCLIFileDigest([NSURL fileURLWithPath: documentPath]);
	NSArray<NSDictionary *> *diagnostics = MADCLISourcesPlanDiagnostics(plan, snapshot, model,
																	   documentDigest, snapshotDigest, bindingsDigest, nil);
	BOOL valid = YES;
	NSDictionary *firstError = nil;
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) {
			valid = NO;
			if (firstError == nil) firstError = diagnostic;
		}
	}
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: @{ @"valid": @(valid),
																@"diagnostics": diagnostics }];
	if (!valid) {
		NSString *code = MADCLISourcesDiagnosticErrorCode(diagnostics);
		outcome.status = MADCLIExitStatusValidation;
		outcome.error = [MADCLICommandError errorWithCode: code
											  reason: [code isEqualToString: @"E_UNSUPPORTED"] ? nil : @"unresolved_plan"
											 message: firstError[@"message"] ?: @"The plan is not ready."
											   phase: @"check"];
	}
	return outcome;
}

#pragma mark - apply

MADCLIOutcome *MADCLISourcesApplyCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsageOutcome(@"sources apply needs PLAN.");
	NSString *against = [context.options stringForOptionNamed: @"against"];
	NSString *snapshotOption = [context.options stringForOptionNamed: @"snapshot"];
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (against.length == 0 || snapshotOption.length == 0 || outOption.length == 0) {
		return MADCLIAuthoringUsageOutcome(@"sources apply needs --against DOC, --snapshot FILE and --out NEW.");
	}
	NSString *documentPath = [context resolvePath: against];
	NSString *out = [context resolvePath: outOption];
	if ([[NSFileManager defaultManager] fileExistsAtPath: out]) {
		return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_CONFLICT",
			[NSString stringWithFormat: @"The destination '%@' already exists.", out], @"output"),
			@"E_CONFLICT", @"output");
	}
	NSError *readError = nil;
	NSDictionary *plan = MADCLIStrictJSONObjectFromFile([context resolvePath: context.operands.firstObject], &readError);
	if (plan == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_INPUT", @"read");
	NSString *snapshotPath = [context resolvePath: snapshotOption];
	NSData *snapshotData = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: snapshotPath] options: 0 error: NULL];
	MADCLISourceSnapshot *snapshot = snapshotData != nil ? MADCLISnapshotFromData(snapshotData, &readError) : nil;
	if (snapshot == nil) {
		return MADCLIAuthoringFailureOutcome(readError ?: MADCLIAuthoringError(@"E_INPUT",
			@"The snapshot could not be read.", @"snapshot"), @"E_INPUT", @"snapshot");
	}
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
	if (document == nil) return failure;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSString *bindingsPath = [context.options stringForOptionNamed: @"bindings"];
	NSString *bindingsDigest = bindingsPath.length > 0
		? MADCLIFileDigest([NSURL fileURLWithPath: [context resolvePath: bindingsPath]]) : nil;
	NSString *snapshotDigest = MADCLIFileDigest([NSURL fileURLWithPath: snapshotPath]);
	NSString *documentDigest = MADCLIFileDigest([NSURL fileURLWithPath: documentPath]);
	NSMutableArray<MADCLISourceMigration *> *migrations = [NSMutableArray array];
	NSArray<NSDictionary *> *diagnostics = MADCLISourcesPlanDiagnostics(plan, snapshot, model,
																	   documentDigest, snapshotDigest, bindingsDigest, migrations);
	NSDictionary *firstError = nil;
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) { firstError = diagnostic; break; }
	}
	if (firstError != nil) {
		NSString *code = MADCLISourcesDiagnosticErrorCode(diagnostics);
		MADCLIOutcome *outcome = [MADCLIOutcome failure: [MADCLICommandError errorWithCode: code
																			   reason: [code isEqualToString: @"E_UNSUPPORTED"] ? nil : @"unresolved_plan"
																			  message: firstError[@"message"]
																				phase: [code isEqualToString: @"E_UNSUPPORTED"] ? @"apply" : @"check"]];
		outcome.body = @{ @"diagnostics": diagnostics };
		return outcome;
	}

	NSString *targetKey = nil;
	MADCLIBindingsSet *bindings = nil;
	NSMutableArray *changeTargets = [NSMutableArray array];
	NSMutableArray *changeDescriptors = [NSMutableArray array];
	NSArray *planChanges = plan[@"changes"];
	for (NSUInteger changeIndex = 0; changeIndex < planChanges.count; changeIndex++) {
		NSDictionary *change = planChanges[changeIndex];
		id target = change[@"target"];
		if (target == nil || target == [NSNull null]) {
			[changeTargets addObject: [NSNull null]];
			[changeDescriptors addObject: [NSNull null]];
			continue;
		}
		if (![target isKindOfClass: [NSString class]]) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_BINDING",
				@"A change target must be a source name or null.", @"bind"), @"E_BINDING", @"bind");
		}
		if (bindingsPath.length == 0) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_BINDING",
				@"The plan names a target binding; pass --bindings with the reviewed file.", @"bind"),
				@"E_BINDING", @"bind");
		}
		if (bindings == nil) {
			bindings = [MADCLIBindingsSet bindingsWithPath: [context resolvePath: bindingsPath]
												  document: document
													 error: &readError];
			if (bindings == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_BINDING", @"bind");
		}
		NSString *changeTargetKey = target;
		MADQLSourceDescriptor *descriptor = bindings.sources[changeTargetKey];
		if (descriptor == nil) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The bindings file has no source '%@'.", changeTargetKey], @"bind"),
				@"E_BINDING", @"bind");
		}
		MADEndpointDescriptor *targetEndpoint = MADCLIEndpointForSource(descriptor, NULL);
		if (targetEndpoint == nil || snapshot.endpointSha256 == nil ||
			![targetEndpoint.endpointSHA256 isEqualToString: snapshot.endpointSha256]) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_CREDENTIAL",
				[NSString stringWithFormat:
				 @"The snapshot was captured at %@, not at the %@ endpoint this migration targets.",
				 snapshot.endpointSha256, changeTargetKey], @"snapshot"),
				@"E_CREDENTIAL", @"snapshot");
		}
		if (targetKey == nil) targetKey = changeTargetKey;
		[changeTargets addObject: changeTargetKey];
		[changeDescriptors addObject: descriptor];
	}
	RptqStoreContext *storeContext = document.storeContext;
	// Validate every target vendor before applying any migration, so a refused
	// plan has not partially mutated the open document's working store.
	for (NSUInteger changeIndex = 0; changeIndex < planChanges.count; changeIndex++) {
		id descriptorObject = changeDescriptors[changeIndex];
		if (![descriptorObject isKindOfClass: [MADQLSourceDescriptor class]]) continue;
		MADQLSourceDescriptor *descriptor = (MADQLSourceDescriptor *)descriptorObject;
		NSDictionary *change = planChanges[changeIndex];
		NSNumber *leafID = change[@"leaf"];
		long long leafValue = 0;
		if (!MADCLISourcesIntegerValue(leafID, &leafValue)) continue;
		RptqQuery *leaf = (RptqQuery *)[storeContext objectForEntity: NSStringFromClass([RptqQuery class])
														  identifier: leafValue];
		RptqDatabase *database = leaf.inDatabase;
		if (database == nil) continue;
		if (![MADCLIDriverTokenForDatabase(database) isEqualToString: descriptor.driverToken]) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_UNSUPPORTED",
				@"Version 1 does not change a source's database vendor.", @"apply"),
				@"E_UNSUPPORTED", @"apply");
		}
	}
	for (MADCLISourceMigration *migration in migrations) {
		if (![migration applyToContext: storeContext error: &readError]) {
			NSString *code = [readError.userInfo[@"code"] isKindOfClass: [NSString class]]
				? readError.userInfo[@"code"] : @"E_UNSUPPORTED";
			return MADCLIAuthoringFailureOutcome(readError, code, @"apply");
		}
	}
	for (NSUInteger changeIndex = 0; changeIndex < planChanges.count; changeIndex++) {
		id descriptorObject = changeDescriptors[changeIndex];
		if (![descriptorObject isKindOfClass: [MADQLSourceDescriptor class]]) continue;
		MADQLSourceDescriptor *targetDescriptor = (MADQLSourceDescriptor *)descriptorObject;
		NSDictionary *change = planChanges[changeIndex];
		NSNumber *leafID = change[@"leaf"];
		long long leafValue = 0;
		if (!MADCLISourcesIntegerValue(leafID, &leafValue)) continue;
		RptqQuery *leaf = (RptqQuery *)[storeContext objectForEntity: NSStringFromClass([RptqQuery class])
														  identifier: leafValue];
		if (leaf == nil) continue;
		RptqDatabase *database = leaf.inDatabase;
		if (database == nil) continue;
		NSObject <MADConnectionsPropertiesProtocol> *stored =
			(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
		if (stored != nil) {
			RptqDatabaseCredentals *row = database.ownedByUser;
			row.host = targetDescriptor.isSQLite
				? (targetDescriptor.filePath ?: targetDescriptor.host)
				: targetDescriptor.host;
			row.port = targetDescriptor.port;
			row.server = targetDescriptor.instance ?: targetDescriptor.host;
			row.dbname = targetDescriptor.database ?: targetDescriptor.filePath.lastPathComponent;
			row.key = targetDescriptor.isSQLite
				? [NSString stringWithFormat: @"sqlite3://%@", targetDescriptor.filePath ?: @""]
				: [NSString stringWithFormat: @"%@://%@:%ld/%@", targetDescriptor.driverToken,
				   targetDescriptor.host ?: @"", (long)targetDescriptor.port, targetDescriptor.database ?: @""];
		}
	}
	NSString *temporary = [out.stringByDeletingLastPathComponent stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-sources-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporary];
	if (![document writeToURL: temporaryURL reproducible: NO error: &readError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		return MADCLIAuthoringFailureOutcome(readError, @"E_OUTPUT", @"output");
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil || !MADCLIWriteArtifact(bytes, [NSURL fileURLWithPath: out], YES, &readError)) {
		return MADCLIAuthoringFailureOutcome(readError ?: MADCLIAuthoringError(@"E_OUTPUT",
			@"The migrated document could not be written.", @"output"), @"E_OUTPUT", @"output");
	}
	NSMutableArray<NSDictionary *> *warnings = [NSMutableArray array];
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"warning"]) [warnings addObject: diagnostic];
	}
	NSMutableArray<NSDictionary *> *formulas = [NSMutableArray array];
	for (MADCLISourceMigration *migration in migrations) {
		[formulas addObjectsFromArray: migration.formulaRewrites];
	}
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": @(bytes.length),
											  @"target": targetKey ?: [NSNull null],
											  @"formulas": formulas,
											  @"warnings": warnings }];
}
