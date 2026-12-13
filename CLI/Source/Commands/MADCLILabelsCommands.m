//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLILabelsCommands.m
//  mad
//

#import "MADCLILabelsCommands.h"
#import "MADCLIAuthoringCommands.h"
#import "MADCLIAuthoringSupport.h"

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementLabelLink.h>
#import <MADFoundation/MADSHA256.h>

static NSString *MADCLILabelsHash(NSString *text) {
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding] ?: [NSData data];
	return [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]];
}

static NSArray<NSString *> *MADCLILabelsPlaceholders(NSString *text) {
	NSMutableArray<NSString *> *placeholders = [NSMutableArray array];
	NSRegularExpression *expression =
		[[NSRegularExpression alloc] initWithPattern: @"\\{[A-Za-z_][A-Za-z0-9_]*\\}" options: 0 error: NULL];
	for (NSTextCheckingResult *match in [expression matchesInString: text options: 0 range: NSMakeRange(0, text.length)]) {
		[placeholders addObject: [text substringWithRange: match.range]];
	}
	[placeholders sortUsingSelector: @selector(compare:)];
	return placeholders;
}

static void MADCLILabelsCollect(MADHeadlessDocument *document, NSMutableArray<NSDictionary *> *entries) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSMutableArray<RptqQuery *> *queries = [NSMutableArray array];
	NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([seen containsObject: @(query.identifier)]) continue;
			[seen addObject: @(query.identifier)];
			[queries addObject: query];
		}
	}
	if (model.rootQuery != nil && ![seen containsObject: @(model.rootQuery.identifier)]) [queries addObject: model.rootQuery];
	for (RptqQuery *query in queries) {
		for (RptqDocumentSection *section in [query orderedLayoutSectionsForDocument: model]) {
			for (RptqDocumentSectionRows *row in section.hasRows) {
				for (RptqDocumentElement *element in row.hasObjects) {
					NSString *text = nil;
					NSString *kind = nil;
					if ([element isKindOfClass: [RptqDocumentElementLabel class]]) {
						if (element.type != MADPrintPageElementTypeLabelStatic) continue;
						text = ((RptqDocumentElementLabel *)element).text;
						kind = @"static-label";
					} else if ([element isKindOfClass: [RptqDocumentElementLabelLink class]]) {
						text = ((RptqDocumentElementLabelLink *)element).text;
						kind = @"label-link";
					}
					if (text.length == 0 || kind == nil) continue;
					[entries addObject: @{
						@"id": [NSString stringWithFormat: @"element-%lld", (long long)element.identifier],
						@"element": @(element.identifier),
						@"kind": kind,
						@"source": text,
						@"sourceSha256": MADCLILabelsHash(text),
						@"placeholders": MADCLILabelsPlaceholders(text),
						@"target": @"",
					}];
				}
			}
		}
	}
	[entries sortUsingComparator: ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
		return [a[@"element"] compare: b[@"element"]];
	}];
}

BOOL MADCLIApplyLabelCatalog(MADHeadlessDocument *document, NSDictionary *catalog, NSError **error) {
	if (![catalog[@"version"] isKindOfClass: [NSNumber class]] || [catalog[@"version"] integerValue] != 1) {
		if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED", @"The label catalog version is not 1.", @"labels");
		return NO;
	}
	NSString *expected = catalog[@"documentSha256"];
	NSString *actual = MADCLIFileDigest(document.fileURL);
	if (![expected isKindOfClass: [NSString class]] || ![expected isEqualToString: actual]) {
		if (error) *error = MADCLIAuthoringError(@"E_STALE",
			@"The label catalog was extracted from different document bytes.", @"labels");
		return NO;
	}
	NSDictionary *entries = catalog[@"entries"];
	if (![entries isKindOfClass: [NSArray class]]) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The label catalog has no entries array.", @"labels");
		return NO;
	}
	RptqStoreContext *context = document.storeContext;
	for (NSDictionary *entry in entries) {
		NSNumber *identifier = entry[@"element"];
		if (![identifier isKindOfClass: [NSNumber class]]) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A label entry has no numeric element id.", @"labels");
			return NO;
		}
		RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity:
			NSStringFromClass([RptqDocumentElement class]) identifier: identifier.longLongValue];
		if (element == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_LAYOUT",
				[NSString stringWithFormat: @"The label entry %@ names no element.", identifier], @"labels");
			return NO;
		}
		NSString *target = entry[@"target"];
		if (![target isKindOfClass: [NSString class]] || target.length == 0) continue;
		if ([element isKindOfClass: [RptqDocumentElementLabel class]]) {
			((RptqDocumentElementLabel *)element).text = target;
		} else if ([element isKindOfClass: [RptqDocumentElementLabelLink class]]) {
			((RptqDocumentElementLabelLink *)element).text = target;
		}
	}
	[document invalidateQueryAndModelCaches];
	return YES;
}

MADCLIOutcome *MADCLILabelsExtractCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsageOutcome(@"labels extract needs DOC.");
	NSString *locale = [context.options stringForOptionNamed: @"report-locale"];
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (locale.length == 0 || outOption.length == 0) {
		return MADCLIAuthoringUsageOutcome(@"labels extract needs --report-locale TAG and --out PATH.");
	}
	NSString *path = [context resolvePath: context.operands.firstObject];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: path], &failure);
	if (document == nil) return failure;
	NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
	MADCLILabelsCollect(document, entries);
	NSDictionary *catalog = @{
		@"version": @1,
		@"documentSha256": MADCLIFileDigest(document.fileURL) ?: @"",
		@"baseLocale": @"en",
		@"reportLocale": locale,
		@"entries": entries,
	};
	NSError *writeError = nil;
	NSData *data = MADCLIJSONLine(catalog, &writeError);
	if (data == nil) return MADCLIAuthoringFailureOutcome(writeError, @"E_OUTPUT", @"output");
	NSString *out = [context resolvePath: outOption];
	if (!MADCLIWriteArtifact(data, [NSURL fileURLWithPath: out], YES, &writeError)) {
		return MADCLIAuthoringFailureOutcome(writeError, @"E_OUTPUT", @"output");
	}
	return [MADCLIOutcome successWithBody: @{ @"path": out, @"bytes": @(data.length),
											  @"entries": @(entries.count), @"reportLocale": locale }];
}

MADCLIOutcome *MADCLILabelsCheckCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 1) return MADCLIAuthoringUsageOutcome(@"labels check needs FILE.");
	NSString *against = [context.options stringForOptionNamed: @"against"];
	if (against.length == 0) return MADCLIAuthoringUsageOutcome(@"labels check needs --against DOC.");
	BOOL strict = [context.options hasOptionNamed: @"strict"];
	NSError *readError = nil;
	NSDictionary *catalog = MADCLIStrictJSONObjectFromFile([context resolvePath: context.operands.firstObject], &readError);
	if (catalog == nil) return MADCLIAuthoringFailureOutcome(readError, @"E_INPUT", @"read");
	NSString *documentPath = [context resolvePath: against];
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *document = MADCLIAuthoringOpenDocument(context, [NSURL fileURLWithPath: documentPath], &failure);
	if (document == nil) return failure;
	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	void (^issue)(NSString *, NSString *, NSString *, NSString *) =
		^(NSString *severity, NSString *code, NSString *message, NSString *identifier) {
		NSMutableDictionary *entry = [@{ @"severity": severity, @"code": code, @"message": message } mutableCopy];
		if (identifier.length > 0) entry[@"id"] = identifier;
		[diagnostics addObject: entry];
	};
	if (![catalog[@"version"] isKindOfClass: [NSNumber class]] || [catalog[@"version"] integerValue] != 1) {
		issue(@"error", @"unsupported-version", @"The label catalog version is not 1.", nil);
	}
	NSString *documentDigest = MADCLIFileDigest(document.fileURL);
	if (![catalog[@"documentSha256"] isKindOfClass: [NSString class]] ||
		![catalog[@"documentSha256"] isEqualToString: documentDigest]) {
		issue(@"error", @"stale-document", @"The catalog was extracted from different document bytes.", nil);
	}
	if (![catalog[@"reportLocale"] isKindOfClass: [NSString class]] || [catalog[@"reportLocale"] length] == 0) {
		issue(@"error", @"missing-locale", @"The catalog needs a reportLocale.", nil);
	}
	NSMutableArray<NSDictionary *> *eligible = [NSMutableArray array];
	MADCLILabelsCollect(document, eligible);
	NSMutableDictionary<NSString *, NSDictionary *> *eligibleById = [NSMutableDictionary dictionary];
	for (NSDictionary *entry in eligible) eligibleById[entry[@"id"]] = entry;
	NSArray *entries = catalog[@"entries"];
	NSMutableSet<NSString *> *seenIDs = [NSMutableSet set];
	if ([entries isKindOfClass: [NSArray class]]) {
		for (NSDictionary *entry in entries) {
			if (![entry isKindOfClass: [NSDictionary class]]) continue;
			NSString *identifier = entry[@"id"];
			if (![identifier isKindOfClass: [NSString class]] || identifier.length == 0) {
				issue(@"error", @"missing-id", @"A catalog entry needs a stable id.", nil);
				continue;
			}
			if ([seenIDs containsObject: identifier]) {
				issue(@"error", @"duplicate-id", @"Two entries share one id.", identifier);
			}
			[seenIDs addObject: identifier];
			NSDictionary *source = eligibleById[identifier];
			if (source == nil) {
				issue(@"error", @"unknown-id", @"The catalog names an element this document does not have.", identifier);
				continue;
			}
			NSString *hash = entry[@"sourceSha256"];
			if (![hash isKindOfClass: [NSString class]] || ![hash isEqualToString: source[@"sourceSha256"]]) {
				issue(@"error", @"stale-source", @"The stored original text changed; extract again.", identifier);
			}
			NSArray *expected = source[@"placeholders"];
			NSArray<NSString *> *targetPlaceholders = [entry[@"target"] isKindOfClass: [NSString class]]
				? MADCLILabelsPlaceholders(entry[@"target"]) : @[];
			if (![expected isEqualToArray: targetPlaceholders]) {
				issue(@"error", @"placeholder-mismatch", @"The translation's placeholders differ from the original.", identifier);
			}
			NSString *target = entry[@"target"];
			if (![target isKindOfClass: [NSString class]] || target.length == 0) {
				issue(strict ? @"error" : @"warning", @"untranslated",
					  @"The entry has no translation.", identifier);
			}
		}
	} else {
		issue(@"error", @"missing-entries", @"The catalog needs an entries array.", nil);
	}
	for (NSString *identifier in eligibleById) {
		if (![seenIDs containsObject: identifier]) {
			issue(strict ? @"error" : @"warning", @"missing-entry",
				  @"An eligible element has no catalog entry.", identifier);
		}
	}
	BOOL valid = YES;
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) valid = NO;
	}
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: @{ @"valid": @(valid),
																@"diagnostics": diagnostics,
																@"entries": @(seenIDs.count),
																@"strict": @(strict) }];
	if (!valid) {
		outcome.status = MADCLIExitStatusValidation;
		outcome.error = [MADCLICommandError errorWithCode: @"E_LAYOUT"
											  reason: @"label_catalog_invalid"
											 message: diagnostics.firstObject[@"message"] ?: @"The label catalog is not usable."
											   phase: @"check"];
	}
	return outcome;
}
