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

static NSArray<NSDictionary *> *MADCLISourcesPlanDiagnostics(NSDictionary *plan,
															 MADCLISourceSnapshot *snapshot,
															 RptqDocument *model,
															 NSString *documentDigest,
															 NSString *snapshotDigest,
															 NSString *bindingsDigest) {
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
		NSNumber *leafID = change[@"leaf"];
		RptqQuery *leaf = [leafID isKindOfClass: [NSNumber class]]
			? (RptqQuery *)[model.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
													identifier: leafID.longLongValue] : nil;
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
		NSMutableSet<NSNumber *> *covered = [NSMutableSet set];
		for (NSDictionary *tableChange in tableChanges) {
			NSNumber *occurrence = tableChange[@"occurrence"];
			if (![occurrence isKindOfClass: [NSNumber class]] || occurrence.integerValue < 1 ||
				occurrence.unsignedIntegerValue > tables.count) {
				issue(@"unknown-occurrence", @"A table occurrence is outside the leaf's inputs.");
				continue;
			}
			[covered addObject: occurrence];
			RptqQueryTable *queryTable = tables[occurrence.unsignedIntegerValue - 1];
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
			NSMutableSet<NSString *> *targets = [NSMutableSet set];
			for (RptqDatabaseSchemaField *field in queryTable.databaseSchemaTable.hasFields) {
				NSDictionary *decision = nil;
				for (NSDictionary *candidate in tableChange[@"fields"] ?: @[]) {
					if ([candidate[@"from"] isEqual: field.name]) { decision = candidate; break; }
				}
				NSString *decisionName = decision[@"decision"];
				if ([decisionName isEqual: @"unresolved"] || decisionName == nil) {
					if (decisionName == nil && [target fieldNamed: field.name] == nil) {
						issue(@"unresolved-field", [NSString stringWithFormat:
							@"The field '%@' has no target mapping.", field.name]);
					} else if ([decisionName isEqual: @"unresolved"]) {
						issue(@"unresolved-field", [NSString stringWithFormat:
							@"The field '%@' is still unresolved.", field.name]);
					}
					continue;
				}
				if ([decisionName isEqual: @"map"] || [decisionName isEqual: @"keep"]) {
					NSString *toName = decision[@"to"];
					if (![toName isKindOfClass: [NSString class]] || [target fieldNamed: toName] == nil) {
						issue(@"unknown-field", [NSString stringWithFormat:
							@"The mapping for '%@' names a field the snapshot lacks.", field.name]);
						continue;
					}
					if ([targets containsObject: toName]) {
						issue(@"ambiguous-mapping", [NSString stringWithFormat:
							@"Two stored fields map to '%@'.", toName]);
					}
					[targets addObject: toName];
				} else if (![decisionName isEqual: @"drop"]) {
					issue(@"unknown-decision", [NSString stringWithFormat:
						@"The field '%@' has an unknown decision '%@'.", field.name, decisionName]);
				}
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
					NSArray *from = tableChange[@"from"];
					if ([from isKindOfClass: [NSArray class]] && [from.lastObject isEqual: name]) coveredCount++;
				}
				if (coveredCount < occurrencesByTable[name].integerValue) {
					issue(@"missing-occurrence", [NSString stringWithFormat:
						@"The table '%@' has %@ occurrences; each needs its own reviewed change.",
						name, occurrencesByTable[name]]);
				}
			}
		}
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
	NSMutableDictionary *plan = [@{
		@"version": @1,
		@"documentSha256": documentDigest ?: @"",
		@"snapshotSha256": snapshotDigest ?: @"",
		@"changes": @[ @{ @"leaf": @(selection.leaf.identifier),
						  @"target": targetKey.length > 0 ? targetKey : [NSNull null],
						  @"bindingsSha256": bindingsDigest ?: [NSNull null],
						  @"snapshotSha256": snapshotDigest ?: @"",
						  @"tables": tableChanges } ],
	} mutableCopy];
	plan[@"ready"] = @(MADCLISourcesPlanReady(tableChanges));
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
																	   documentDigest, snapshotDigest, bindingsDigest);
	BOOL valid = YES;
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) valid = NO;
	}
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: @{ @"valid": @(valid),
																@"diagnostics": diagnostics }];
	if (!valid) {
		outcome.status = MADCLIExitStatusValidation;
		outcome.error = [MADCLICommandError errorWithCode: @"E_BINDING"
											  reason: @"unresolved_plan"
											 message: diagnostics.firstObject[@"message"] ?: @"The plan is not ready."
											   phase: @"check"];
	}
	return outcome;
}

#pragma mark - apply

static RptqDatabaseSchemaTable *MADCLISourcesSchemaTable(RptqDatabase *database, MADCLISnapshotTable *snapshotTable,
														  RptqStoreContext *context) {
	NSString *name = MADCLISourcesTableName(snapshotTable);
	RptqDatabaseSchemaTable *table = [database getTableWithName: name];
	if (table == nil) {
		table = [RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext: context
																						name: name
																				andQueryable: YES];
		[database addHasTablesObject: table];
	}
	NSMutableArray<RptqDatabaseSchemaField *> *fields =
		[table.hasFields.array mutableCopy] ?: [NSMutableArray array];
	for (MADCLISnapshotField *snapshotField in snapshotTable.fields) {
		RptqDatabaseSchemaField *field = nil;
		for (RptqDatabaseSchemaField *candidate in fields) {
			if ([candidate.name isEqualToString: snapshotField.name]) { field = candidate; break; }
		}
		if (field == nil) {
			MADDatabaseField *definition = [[MADDatabaseField alloc] initWithName: snapshotField.name];
			field = [RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext: context
																						  andField: definition];
			[fields addObject: field];
		}
		field.dataType = snapshotField.dataType;
		field.dataTypeNative = snapshotField.nativeType;
		field.width = snapshotField.width;
		field.decimals = snapshotField.scale;
		field.primaryKey = snapshotField.primaryKey;
	}
	table.hasFields = [NSOrderedSet orderedSetWithArray: fields];
	return table;
}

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
	NSArray<NSDictionary *> *diagnostics = MADCLISourcesPlanDiagnostics(plan, snapshot, model,
																	   documentDigest, snapshotDigest, bindingsDigest);
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) {
			MADCLIOutcome *outcome = [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_BINDING"
																				   reason: @"unresolved_plan"
																				  message: diagnostic[@"message"]
																					phase: @"check"]];
			outcome.body = @{ @"diagnostics": diagnostics };
			return outcome;
		}
	}

	NSString *targetKey = nil;
	MADQLSourceDescriptor *targetDescriptor = nil;
	if (bindingsPath.length > 0 && plan[@"changes"][0][@"target"] != [NSNull null]) {
		MADCLIBindingsSet *bindings = [MADCLIBindingsSet bindingsWithPath: [context resolvePath: bindingsPath]
																 document: document
																	error: &readError];
		if (bindings == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_BINDING", @"bind");
		targetKey = plan[@"changes"][0][@"target"];
		targetDescriptor = bindings.sources[targetKey];
		if (targetDescriptor == nil) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The bindings file has no source '%@'.", targetKey], @"bind"),
				@"E_BINDING", @"bind");
		}
	}
	RptqStoreContext *storeContext = document.storeContext;
	for (NSDictionary *change in plan[@"changes"]) {
		NSNumber *leafID = change[@"leaf"];
		RptqQuery *leaf = (RptqQuery *)[storeContext objectForEntity: NSStringFromClass([RptqQuery class])
														  identifier: leafID.longLongValue];
		if (leaf == nil) continue;
		if (leaf.upstreamOfTable.count > 0) {
			return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_UNSUPPORTED",
				@"This leaf feeds a composed root; rebuild or re-compose the report after migrating a standard report.",
				@"apply"), @"E_UNSUPPORTED", @"apply");
		}
		RptqDatabase *database = leaf.inDatabase;
		// A formula or label link may carry an opaque expression that we cannot
		// rewrite from metadata alone; refuse rather than guess.
		for (RptqDocumentSection *section in [leaf orderedLayoutSectionsForDocument: model]) {
			for (RptqDocumentSectionRows *row in section.hasRows) {
				for (RptqDocumentElement *element in row.hasObjects) {
					if ([element isKindOfClass: [RptqDocumentElementFormula class]] ||
						[element isKindOfClass: [RptqDocumentElementLabelLink class]]) {
						return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_UNSUPPORTED",
							[NSString stringWithFormat:
							 @"The element %lld carries an expression or link that this migration cannot rewrite safely; repair it in the designer.",
							 (long long)element.identifier], @"apply"),
							@"E_UNSUPPORTED", @"apply");
					}
				}
			}
		}
		NSArray<RptqQueryTable *> *queryTables = MADCLISourcesOrderedTables(leaf);
		for (NSDictionary *tableChange in change[@"tables"]) {
			NSNumber *occurrence = tableChange[@"occurrence"];
			RptqQueryTable *queryTable = queryTables[occurrence.unsignedIntegerValue - 1];
			NSArray *to = tableChange[@"to"];
			MADCLISnapshotTable *targetTable = [snapshot tableNamed: to];
			if (targetTable == nil) continue;
			RptqDatabaseSchemaTable *schemaTable = MADCLISourcesSchemaTable(database, targetTable, storeContext);
			queryTable.databaseSchemaTable = schemaTable;
			for (RptqQueryField *field in queryTable.hasQueryFields) {
				NSString *oldName = field.databaseSchemaField.name;
				NSString *toName = nil;
				for (NSDictionary *decision in tableChange[@"fields"] ?: @[]) {
					if (![decision[@"from"] isEqual: oldName]) continue;
					if ([decision[@"decision"] isEqual: @"drop"]) {
						return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_UNSUPPORTED",
							[NSString stringWithFormat: @"The migration drops '%@.%@'; a report layout may still bind it. Map it to a field instead.",
							 tableChange[@"from"], oldName], @"apply"), @"E_UNSUPPORTED", @"apply");
					}
					if ([decision[@"decision"] isEqual: @"map"] || [decision[@"decision"] isEqual: @"keep"]) {
						toName = decision[@"to"];
					}
					break;
				}
				if (toName == nil && [schemaTable.hasFields.array count] > 0) {
					for (RptqDatabaseSchemaField *candidate in schemaTable.hasFields) {
						if ([candidate.name isEqual: oldName]) { toName = oldName; break; }
					}
				}
				if (toName == nil) continue;
				for (RptqDatabaseSchemaField *candidate in schemaTable.hasFields) {
					if ([candidate.name isEqual: toName]) {
						field.databaseSchemaField = candidate;
						break;
					}
				}
			}
		}
		if (targetDescriptor != nil) {
			if (![MADCLIDriverTokenForDatabase(database) isEqualToString: targetDescriptor.driverToken]) {
				return MADCLIAuthoringFailureOutcome(MADCLIAuthoringError(@"E_UNSUPPORTED",
					@"Version 1 does not change a source's database vendor.", @"apply"),
					@"E_UNSUPPORTED", @"apply");
			}
			NSObject <MADConnectionsPropertiesProtocol> *stored =
				(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
			if (stored != nil) {
				RptqDatabaseCredentals *row = database.ownedByUser;
				row.host = targetDescriptor.host;
				row.port = targetDescriptor.port;
				row.server = targetDescriptor.instance ?: targetDescriptor.host;
				row.dbname = targetDescriptor.database ?: targetDescriptor.filePath.lastPathComponent;
				row.key = targetDescriptor.isSQLite
					? [NSString stringWithFormat: @"sqlite3://%@", targetDescriptor.filePath ?: @""]
					: [NSString stringWithFormat: @"%@://%@:%ld/%@", targetDescriptor.driverToken,
					   targetDescriptor.host ?: @"", (long)targetDescriptor.port, targetDescriptor.database ?: @""];
			}
		}
	}
	NSString *temporary = [out.stringByDeletingLastPathComponent stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-sources-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporary];
	if (![document writeToURL: temporaryURL reproducible: NO error: &readError]) {
		return MADCLIAuthoringFailureOutcome(readError, @"E_OUTPUT", @"output");
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil || !MADCLIWriteArtifact(bytes, [NSURL fileURLWithPath: out], YES, &readError)) {
		return MADCLIAuthoringFailureOutcome(readError ?: MADCLIAuthoringError(@"E_OUTPUT",
			@"The migrated document could not be written.", @"output"), @"E_OUTPUT", @"output");
	}
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": @(bytes.length),
											  @"target": targetKey ?: [NSNull null] }];
}
