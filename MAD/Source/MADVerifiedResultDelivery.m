//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADVerifiedResultDelivery.m
//  MAD
//
//  See MADVerifiedResultDelivery.h.
//

#import "MADVerifiedResultDelivery.h"
#import "MADVerifiedRenderingInternal.h"

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADQLError.h>
#import <MAD/MADReceiptV3.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/MADDocumentRenderDataSource.h>
#import <MADFoundation/MADSHA256.h>
#import <MADSqlite3/MADDataTableFast.h>
#import "../../MADSqlite3/Source/MADDataTableFastInternal.h"

@interface MADVerifiedResultView ()
@property (nonatomic, readwrite) MADVerifiedResultOperation operation;
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@property (nonatomic, readwrite) BOOL metadataValidated;
@property (nonatomic, readwrite, copy, nullable) NSNumber *declaredRowCount;
@property (nonatomic, readwrite, copy, nullable) NSNumber *observedRowCount;
@property (nonatomic, readwrite) MADVerifiedResultStructureState structureState;
@property (nonatomic, readwrite) MADVerifiedResultContentState contentVerificationState;
@property (nonatomic, readwrite) BOOL structurallyAvailable;
@property (nonatomic, readwrite) BOOL contentVerified;
@property (nonatomic, readwrite) BOOL mayConsumeRows;
@property (nonatomic, readwrite, copy, nullable) NSString *rowConsumptionRefusalReason;
@property (nonatomic, readwrite, copy, nullable) NSError *failureError;
@property (nonatomic, readwrite) BOOL cancelled;
@property (nonatomic, readwrite) BOOL declaredOnly;
@property (nonatomic, readwrite) BOOL reusedCurrentVerification;
@property (nonatomic, readwrite) uint64_t mapBytesVerifiedDuringObservation;
@property (nonatomic, readwrite) uint64_t rowBytesHashedDuringObservation;
@property (nonatomic, readwrite) uint64_t snapshotBytesCopiedDuringObservation;
@property (nonatomic, readwrite, strong, nullable) MADVerifiedResultObservation *rawObservation;
@end

@implementation MADVerifiedResultView
@end

#pragma mark - Delivery

@interface MADVerifiedResultDelivery ()
@property (nonatomic, readwrite, copy) NSString *documentURLPath;
@property (nonatomic, readwrite, copy) NSString *documentFingerprint;
@property (nonatomic, readwrite, copy) NSString *publicationId;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@property (nonatomic, readwrite, copy) NSString *executedAt;
@property (nonatomic, readwrite, strong) MADVerifiedResult *handle;
@property (nonatomic, readwrite) BOOL isClosed;
@property (nonatomic, copy, nullable) NSString *storedParameterDeclarationDigest;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *storedNormalizedParameterValues;
@end

static NSError *MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorCode code,
												   NSString *category,
												   NSString *reason,
												   NSString *message,
												   NSString *generation) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message;
	if (category.length > 0) info[MADVerifiedResultFailureCategoryErrorKey] = category;
	if (reason.length > 0) info[MADVerifiedResultReasonErrorKey] = reason;
	if (generation.length > 0) info[MADVerifiedResultEntryGenerationErrorKey] = generation;
	return [NSError errorWithDomain: MADVerifiedResultErrorDomain code: code userInfo: info];
}

static BOOL MADVerifiedDeliveryValidateParameterBinding(NSArray<MADQLParameterDeclaration *> *declarations,
														NSDictionary<NSString *, id> *normalizedValues,
														NSString *storedDigest,
														NSDictionary<NSString *, id> *storedValues,
														NSError **error) {
	declarations = declarations ?: @[];
	if (declarations.count > 0) {
		if (storedValues == nil || storedDigest.length == 0) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The verified result's parameter evidence is unavailable.", @"read", nil, nil);
			}
			return NO;
		}
		NSString *documentDigest = MADPublicationParameterDeclarationDigest(declarations);
		if (documentDigest == nil ||
			[documentDigest caseInsensitiveCompare: storedDigest] != NSOrderedSame) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The verified result was produced with different parameter declarations.", @"read", nil, nil);
			}
			return NO;
		}
		NSDictionary<NSString *, id> *normalizedSupplied = nil;
		NSDictionary<NSString *, id> *normalizedStored = nil;
		NSError *normalizeError = nil;
		if (!MADPublicationNormalizeParameterValues(declarations, normalizedValues ?: @{}, NO, &normalizedSupplied, &normalizeError) ||
			!MADPublicationNormalizeParameterValues(declarations, storedValues, NO, &normalizedStored, &normalizeError)) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The parameter values do not match the verified publication.", @"read", nil, nil);
			}
			return NO;
		}
		if (![(normalizedSupplied ?: @{}) isEqualToDictionary: (normalizedStored ?: @{})]) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The parameter values do not match the verified publication.", @"read", nil, nil);
			}
			return NO;
		}
	} else {
		BOOL storedValuesEmpty = storedValues == nil || storedValues.count == 0;
		BOOL digestEmptyOrAbsent = storedDigest.length == 0;
		if (!digestEmptyOrAbsent) {
			NSString *emptyDigest = MADPublicationParameterDeclarationDigest(@[]);
			if (emptyDigest == nil ||
				[emptyDigest caseInsensitiveCompare: storedDigest] != NSOrderedSame) {
				if (error != NULL) {
					*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The verified result was produced with different parameter declarations.", @"read", nil, nil);
				}
				return NO;
			}
		}
		BOOL suppliedEmpty = normalizedValues == nil || normalizedValues.count == 0;
		if (!storedValuesEmpty || !suppliedEmpty) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The verified publication declares no parameters.", @"read", nil, nil);
			}
			return NO;
		}
	}
	return YES;
}

@implementation MADVerifiedResultDelivery

// Declared NS_UNAVAILABLE in the header; GNUstep does not diagnose the
// declaration here, so let the designated initializer reject the missing
// evidence rather than leaving a partially initialized object.
- (instancetype)init {
	self = [self initWithHandle:(MADVerifiedResult * _Nonnull)nil
					documentURL:(NSURL * _Nonnull)nil
			  documentFingerprint:(NSString * _Nonnull)nil
	   parameterDeclarationDigest:nil
		  normalizedParameterValues:nil
						   error:NULL];
	return self;
}

+ (instancetype)new {
	return [[self alloc] init];
}

+ (NSString *)queryIdentifierForQuery:(nullable RptqQuery *)query
							 document:(nullable id<MADDocumentDataProtocol>)document {
	if (query == nil) return @"0";
	RptqDocument *model = document != nil ? document.activeDocumentModel : nil;
	BOOL root = model != nil ? [query isLayoutRootInDocument: model] : (query.rootOfDocument != nil);
	return root ? @"0" : [NSString stringWithFormat: @"%lld", (long long)query.identifier];
}

- (instancetype)initWithHandle:(MADVerifiedResult *)handle
					 documentURL:(NSURL *)documentURL
			   documentFingerprint:(NSString *)documentFingerprint
	   parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
		  normalizedParameterValues:(NSDictionary<NSString *, id> *)normalizedParameterValues
						   error:(NSError **)error {
	if (handle == nil || documentURL == nil || documentFingerprint.length == 0) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified delivery binding is incomplete.", @"read", nil, nil);
		}
		return nil;
	}
	MADReceiptV3CheckedFacts required = MADReceiptV3CheckedFactsMetadataIntegrity |
		MADReceiptV3CheckedFactsExecutionDefinition |
		MADReceiptV3CheckedFactsParameterBinding |
		MADReceiptV3CheckedFactsExecutionContextBinding |
		MADReceiptV3CheckedFactsSources |
		MADReceiptV3CheckedFactsNodePlan |
		MADReceiptV3CheckedFactsMapAssociations |
		MADReceiptV3CheckedFactsMapContentIdentity;
	if (handle.isClosed || handle.isInvalidated || !handle.metadataValidated ||
		!handle.wholePublicationMapsVerified ||
		(handle.checkedFacts & required) != required) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result has not completed independent metadata verification.", @"read", nil, nil);
		}
		return nil;
	}
	if (self = [super init]) {
		_handle = handle;
		_documentURLPath = [[documentURL URLByStandardizingPath] path] ?: documentURL.path ?: @"";
		_documentFingerprint = [documentFingerprint copy];
		_storedParameterDeclarationDigest = [parameterDeclarationDigest copy];
		_storedNormalizedParameterValues = [normalizedParameterValues copy];
		_publicationId = [handle.publicationId copy];
		_publishedAt = [handle.publishedAt copy] ?: @"";
		_executedAt = [handle.executedAt copy] ?: @"";
	}
	return self;
}

- (void)dealloc {
	[_handle closeWithError:NULL];
}

- (BOOL)bindToDocumentAtURL:(NSURL *)documentURL
				   document:(id<MADDocumentDataProtocol>)document
	normalizedParameterValues:(NSDictionary<NSString *, id> *)normalizedValues
					  error:(NSError **)error {
	NSString *requestedPath = [[documentURL URLByStandardizingPath] path] ?: documentURL.path ?: @"";
	if (![requestedPath isEqualToString: self.documentURLPath]) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result belongs to a different document.", @"read", nil, nil);
		}
		return NO;
	}
	NSString *actualFingerprint = MADPublicationDocumentFingerprint(documentURL, NULL);
	if (actualFingerprint.length == 0 ||
		[actualFingerprint caseInsensitiveCompare: self.documentFingerprint] != NSOrderedSame) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The document changed after its verified result was provisioned.", @"read", nil, nil);
		}
		return NO;
	}
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
		if (error != NULL) *error = declarationError;
		return NO;
	}
	declarations = declarations ?: @[];
	return MADVerifiedDeliveryValidateParameterBinding(declarations, normalizedValues,
		self.storedParameterDeclarationDigest, self.storedNormalizedParameterValues, error);
}

- (BOOL)validateNormalizedParameterValues:(NSDictionary<NSString *, id> *)normalizedValues
							 declarations:(NSArray<MADQLParameterDeclaration *> *)declarations
									error:(NSError **)error {
	return MADVerifiedDeliveryValidateParameterBinding(declarations, normalizedValues,
		self.storedParameterDeclarationDigest, self.storedNormalizedParameterValues, error);
}

- (BOOL)hasEntryForQueryIdentifier:(NSString *)queryIdentifier {
	return queryIdentifier.length > 0 && [self.handle entryForQueryIdentifier: queryIdentifier] != nil;
}

- (NSString *)generationForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier.length == 0) return nil;
	return [self.handle entryForQueryIdentifier: queryIdentifier].generation;
}

- (BOOL)validateRequestedGeneration:(NSString *)requestedGeneration
				  forQueryIdentifier:(NSString *)queryIdentifier
								error:(NSError **)error {
	MADVerifiedResultEntry *entry = queryIdentifier.length > 0
		? [self.handle entryForQueryIdentifier: queryIdentifier] : nil;
	if (entry == nil) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The requested result is not part of the verified publication.", @"read", nil, nil);
		}
		return NO;
	}
	if (requestedGeneration != nil && ![requestedGeneration isEqualToString: entry.generation]) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The reviewed generation is not available in the verified publication.", @"read", nil, nil);
		}
		return NO;
	}
	return YES;
}

- (MADVerifiedResultEntry *)entryForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier.length == 0) return nil;
	return [self.handle entryForQueryIdentifier: queryIdentifier];
}

- (MADVerifiedResultView *)metadataViewForQueryIdentifier:(NSString *)queryIdentifier
														   error:(NSError **)error {
	MADVerifiedResultObservation *observation = [self.handle observeOperation: MADVerifiedResultOperationInspectMetadata
																  queryIdentifiers: @[ queryIdentifier ?: @"" ]
																	 freshContent: NO
																			error: NULL];
	MADVerifiedResultView *view = [[MADVerifiedResultView alloc] init];
	view.operation = observation.operation;
	view.queryIdentifier = observation.selectedQueryIdentifiers.firstObject ?: queryIdentifier ?: @"";
	view.rawObservation = observation;
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: queryIdentifier];
	view.generation = entry.generation ?: @"";
	view.publishedAt = self.publishedAt;
	view.metadataValidated = observation.metadataValidated;
	view.declaredOnly = YES;
	MADVerifiedResultEntryObservation *entryObservation = [observation entryObservationForQueryIdentifier: queryIdentifier];
	view.declaredRowCount = entryObservation.declaredRowCount;
	// Deliberately no retained observed count, structure, content or
	// consumption claim: a metadata-only operation establishes none of them.
	view.observedRowCount = nil;
	view.structureState = MADVerifiedResultStructureStateUnobserved;
	view.contentVerificationState = MADVerifiedResultContentStateUnchecked;
	view.structurallyAvailable = NO;
	view.contentVerified = NO;
	view.mayConsumeRows = NO;
	view.rowConsumptionRefusalReason = observation.metadataValidated ? @"inspection_only"
		: (observation.rowConsumptionRefusalReason ?: @"metadata_unvalidated");
	view.failureError = entryObservation.failureError ?: observation.failureError;
	if (view.failureError == nil && !observation.metadataValidated) {
		view.failureError = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorReceiptInvalid,
			@"inconsistent_metadata", @"metadata_unvalidated",
			@"The published result metadata could not be validated.", entry.generation);
	}
	view.cancelled = observation.cancelled;
	view.reusedCurrentVerification = NO;
	view.mapBytesVerifiedDuringObservation = observation.mapBytesVerifiedDuringObservation;
	view.rowBytesHashedDuringObservation = observation.rowBytesHashedDuringObservation;
	view.snapshotBytesCopiedDuringObservation = observation.snapshotBytesCopiedDuringObservation;
	if (error != NULL) *error = view.failureError;
	return view;
}

- (MADVerifiedResultView *)observationViewForOperation:(MADVerifiedResultOperation)operation
											  queryIdentifier:(NSString *)queryIdentifier
												 freshContent:(BOOL)freshContent
														error:(NSError **)error {
	MADVerifiedResultEntry *priorEntry = [self entryForQueryIdentifier: queryIdentifier];
	BOOL priorStructurallyVerified = priorEntry != nil &&
		priorEntry.structureState == MADVerifiedResultStructureStateValid &&
		priorEntry.contentVerificationState == MADVerifiedResultContentStateVerified;
	MADVerifiedResultObservation *observation = [self.handle observeOperation: operation
																  queryIdentifiers: @[ queryIdentifier ?: @"" ]
																	 freshContent: freshContent
																			error: NULL];
	NSError *validationError = nil;
	if (![self.handle validateObservation: observation error: &validationError]) {
		// The immutable observation still records its captured facts; the
		// boundary revalidation failure is reported through the view error.
	}
	MADVerifiedResultView *view = [[MADVerifiedResultView alloc] init];
	view.operation = observation.operation;
	view.queryIdentifier = observation.selectedQueryIdentifiers.firstObject ?: queryIdentifier ?: @"";
	view.rawObservation = observation;
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: queryIdentifier];
	view.generation = entry.generation ?: @"";
	view.publishedAt = self.publishedAt;
	view.metadataValidated = observation.metadataValidated;
	view.declaredOnly = NO;
	MADVerifiedResultEntryObservation *entryObservation = [observation entryObservationForQueryIdentifier: queryIdentifier];
	view.declaredRowCount = entryObservation.declaredRowCount;
	view.observedRowCount = entryObservation.observedRowCount;
	view.structureState = entryObservation.structureState;
	view.contentVerificationState = entryObservation.contentVerificationState;
	view.structurallyAvailable = observation.metadataValidated && observation.selectionCurrent &&
		entryObservation != nil && entryObservation.structurallyAvailable &&
		entryObservation.structureState == MADVerifiedResultStructureStateValid &&
		entryObservation.failureError == nil && observation.failureError == nil;
	view.contentVerified = observation.metadataValidated && observation.selectionCurrent &&
		entryObservation != nil &&
		entryObservation.contentVerificationState == MADVerifiedResultContentStateVerified &&
		entryObservation.failureError == nil && observation.failureError == nil;
	view.mayConsumeRows = operation == MADVerifiedResultOperationConsumeRows &&
		observation.mayConsumeRows && entryObservation.rowConsumptionPermitted &&
		entryObservation.failureError == nil && observation.failureError == nil &&
		!observation.cancelled;
	view.rowConsumptionRefusalReason = observation.rowConsumptionRefusalReason;
	view.cancelled = observation.cancelled;
	view.failureError = entryObservation.failureError ?: observation.failureError ?: validationError;
	if (view.failureError == nil && !view.structurallyAvailable) {
		if (observation.cancelled) {
			view.failureError = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorCancelled,
				@"cancelled", @"cancelled", @"The operation was cancelled.", entry.generation);
		} else if (entryObservation.structureState == MADVerifiedResultStructureStateInvalid) {
			view.failureError = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorStructuralDamage,
				@"structural_damage", @"structure_invalid",
				@"The published result's structure does not match its verified metadata.", entry.generation);
		} else if (entryObservation.structureState == MADVerifiedResultStructureStateUnavailable) {
			view.failureError = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorIO,
				nil, @"structure_unavailable", @"The verified result structure could not be observed.", entry.generation);
		} else {
			view.failureError = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated,
				nil, @"structure_unobserved", @"The verified result structure has not been observed.", entry.generation);
		}
	}
	if (view.failureError == nil && operation == MADVerifiedResultOperationConsumeRows && !view.mayConsumeRows) {
		NSString *reason = view.rowConsumptionRefusalReason;
		if ([reason isEqualToString: @"content_invalid"] || [reason isEqualToString: @"structure_invalid"]) {
			view.failureError = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorStructuralDamage,
				@"structural_damage", reason ?: @"structure_invalid",
				@"The published result is not usable.", entry.generation);
		} else if ([reason isEqualToString: @"content_unchecked"] || [reason isEqualToString: @"operation_failed"]) {
			view.failureError = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorStructuralDamage,
				@"content_digest_mismatch", reason ?: @"content_unchecked",
				@"The published result content could not be verified.", entry.generation);
		}
	}
	view.reusedCurrentVerification = priorStructurallyVerified && !freshContent &&
		observation.mapBytesVerifiedDuringObservation == 0 &&
		observation.rowBytesHashedDuringObservation == 0 &&
		observation.snapshotBytesCopiedDuringObservation == 0;
	view.mapBytesVerifiedDuringObservation = observation.mapBytesVerifiedDuringObservation;
	view.rowBytesHashedDuringObservation = observation.rowBytesHashedDuringObservation;
	view.snapshotBytesCopiedDuringObservation = observation.snapshotBytesCopiedDuringObservation;
	if (error != NULL) *error = view.failureError;
	return view;
}

- (MADVerifiedResultView *)structureViewForQueryIdentifier:(NSString *)queryIdentifier
												 freshContent:(BOOL)freshContent
														error:(NSError **)error {
	return [self observationViewForOperation: MADVerifiedResultOperationInspectStructure
							 queryIdentifier: queryIdentifier
								freshContent: freshContent
									   error: error];
}

- (MADVerifiedResultView *)consumeViewForQueryIdentifier:(NSString *)queryIdentifier
											   freshContent:(BOOL)freshContent
													  error:(NSError **)error {
	return [self observationViewForOperation: MADVerifiedResultOperationConsumeRows
							 queryIdentifier: queryIdentifier
								freshContent: freshContent
									   error: error];
}

- (BOOL)revalidateView:(MADVerifiedResultView *)view
				 error:(NSError **)error {
	if (view == nil || view.rawObservation == nil) {
		if (error != NULL) {
			*error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
				@"observation_invalid", @"The verified result observation is unavailable.", nil);
		}
		return NO;
	}
	NSError *validationError = nil;
	if (![self.handle validateObservation: view.rawObservation error: &validationError]) {
		if (error != NULL) {
			*error = validationError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
				@"observation_stale", @"The verified result observation is no longer current.", view.generation);
		}
		return NO;
	}
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: view.queryIdentifier];
	if (entry == nil || self.handle.isClosed || self.handle.isInvalidated ||
		entry.structureState != MADVerifiedResultStructureStateValid ||
		entry.contentVerificationState != MADVerifiedResultContentStateVerified) {
		if (error != NULL) {
			*error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
				@"entry_not_usable", @"The verified result entry is no longer usable.", view.generation);
		}
		return NO;
	}
	if (view.operation == MADVerifiedResultOperationConsumeRows &&
		(!view.mayConsumeRows || entry.rowContentVerified == NO)) {
		if (error != NULL) {
			*error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
				@"consumption_not_permitted", @"Row consumption is no longer permitted.", view.generation);
		}
		return NO;
	}
	return YES;
}

- (nullable MADReportExportSource *)newSourceForQueryIdentifier:(NSString *)queryIdentifier
														   document:(id<MADDocumentDataProtocol>)document
															  query:(nullable RptqQuery *)query
												fullStreamFresh:(BOOL)fullStreamFresh
															error:(NSError **)error {
	RptqDocument *model = document.activeDocumentModel;
	BOOL root = query == nil || [query isLayoutRootInDocument: model];
	NSString *factoryIdentifier = root ? @"0" : [NSString stringWithFormat: @"%lld", (long long)query.identifier];
	if (![factoryIdentifier isEqualToString: queryIdentifier]) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result does not match the requested query.", @"read", nil, nil);
		}
		return nil;
	}
	NSError *tableError = nil;
	MADDataTableFast *table = [self.handle newVerifiedTableForQueryIdentifier: queryIdentifier
														freshContentVerification: NO
																		  error: &tableError];
	if (table == nil) {
		if (error != NULL) *error = tableError;
		return nil;
	}
	NSError *sourceError = nil;
	MADReportExportSource *source = [MADReportExportSource verifiedSourceWithTable: table
																		  document: document
																			 query: query
						   fullStreamFreshContentVerification: fullStreamFresh
																			 error: &sourceError];
	if (source == nil) {
		[table closeConnections];
		if (error != NULL) *error = sourceError;
		return nil;
	}
	return source;
}

- (nullable MADReportExportSource *)newExportSourceForQueryIdentifier:(NSString *)queryIdentifier
																 document:(id<MADDocumentDataProtocol>)document
																	query:(nullable RptqQuery *)query
															  consumeView:(MADVerifiedResultView *)consumeView
																	error:(NSError **)error {
	if (consumeView == nil || consumeView.operation != MADVerifiedResultOperationConsumeRows ||
		!consumeView.mayConsumeRows || consumeView.failureError != nil || consumeView.cancelled ||
		![consumeView.queryIdentifier isEqualToString: queryIdentifier]) {
		if (error != NULL) {
			*error = consumeView.failureError;
		}
		return nil;
	}
	NSError *revalidateError = nil;
	if (![self revalidateView: consumeView error: &revalidateError]) {
		if (error != NULL) *error = revalidateError;
		return nil;
	}
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: queryIdentifier];
	if (entry == nil || ![entry.generation isEqualToString: consumeView.generation] ||
		!entry.rowContentVerified ||
		entry.contentVerificationState != MADVerifiedResultContentStateVerified ||
		entry.structureState != MADVerifiedResultStructureStateValid) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result entry is no longer usable.", @"read", nil, nil);
		}
		return nil;
	}
	return [self newSourceForQueryIdentifier: queryIdentifier
									document: document
									   query: query
							  fullStreamFresh: NO
									   error: error];
}

- (nullable MADReportExportSource *)newPresentationSourceForQueryIdentifier:(NSString *)queryIdentifier
																  document:(id<MADDocumentDataProtocol>)document
																	 query:(nullable RptqQuery *)query
															 structureView:(MADVerifiedResultView *)structureView
																	 error:(NSError **)error {
	if (structureView == nil || structureView.operation != MADVerifiedResultOperationInspectStructure ||
		!structureView.structurallyAvailable || structureView.failureError != nil ||
		![structureView.queryIdentifier isEqualToString: queryIdentifier]) {
		if (error != NULL) {
			*error = structureView.failureError;
		}
		return nil;
	}
	NSError *revalidateError = nil;
	if (![self revalidateView: structureView error: &revalidateError]) {
		if (error != NULL) *error = revalidateError;
		return nil;
	}
	return [self newSourceForQueryIdentifier: queryIdentifier
									document: document
									   query: query
							  fullStreamFresh: YES
									   error: error];
}

- (BOOL)closeWithError:(NSError **)error {
	if (self.isClosed) return YES;
	BOOL ok = [self.handle closeWithError: error];
	if (ok || self.handle.isClosed) self.isClosed = YES;
	return ok;
}

@end

#pragma mark - Verified rendering (R1.0D5)

static void MADVerifiedLayoutAppendU64(NSMutableData *data, uint64_t value) {
	uint8_t bytes[8];
	for (unsigned i = 0; i < 8; i++) bytes[i] = (uint8_t)((value >> (56u - 8u * i)) & 0xffu);
	[data appendBytes:bytes length:sizeof(bytes)];
}

static void MADVerifiedLayoutAppendI64(NSMutableData *data, int64_t value) {
	MADVerifiedLayoutAppendU64(data, (uint64_t)value);
}

static void MADVerifiedLayoutAppendString(NSMutableData *data, uint8_t tag, NSString * _Nullable string) {
	uint8_t header[2] = { tag, string != nil ? 1 : 0 };
	[data appendBytes:header length:2];
	if (string == nil) return;
	NSData *utf8 = [string dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	MADVerifiedLayoutAppendU64(data, (uint64_t)utf8.length);
	if (utf8.length > 0) [data appendData:utf8];
}

static BOOL MADVerifiedRoleIsDecimal(NSString *role) {
	if (role.length == 0) return NO;
	for (NSUInteger i = 0; i < role.length; i++) {
		unichar c = [role characterAtIndex:i];
		if (c < '0' || c > '9') return NO;
	}
	return YES;
}

static NSComparisonResult MADVerifiedCompareEntries(MADVerifiedEntryIdentity *left, MADVerifiedEntryIdentity *right) {
	NSString *l = left.queryIdentifier ?: @"";
	NSString *r = right.queryIdentifier ?: @"";
	BOOL ld = MADVerifiedRoleIsDecimal(l);
	BOOL rd = MADVerifiedRoleIsDecimal(r);
	if (ld && rd) {
		long long lv = [l longLongValue];
		long long rv = [r longLongValue];
		if (lv != rv) return lv < rv ? NSOrderedAscending : NSOrderedDescending;
	} else if (ld != rd) {
		return ld ? NSOrderedAscending : NSOrderedDescending;
	} else {
		NSComparisonResult c = [l compare:r];
		if (c != NSOrderedSame) return c;
	}
	NSArray<NSString *> *leftTie = @[ left.generation ?: @"", left.rowFileSha256 ?: @"",
		left.columnMapSha256 ?: @"", left.publicationId ?: @"", left.metadataSha256 ?: @"" ];
	NSArray<NSString *> *rightTie = @[ right.generation ?: @"", right.rowFileSha256 ?: @"",
		right.columnMapSha256 ?: @"", right.publicationId ?: @"", right.metadataSha256 ?: @"" ];
	return [[leftTie componentsJoinedByString:@"\x1f"] compare:[rightTie componentsJoinedByString:@"\x1f"]];
}

NSString *MADLayoutDependencyConsumedEntriesDigestV1(NSString *verificationClass,
													 NSArray<MADVerifiedEntryIdentity *> *consumedEntries) {
	NSString *classToken = verificationClass.length > 0
		? verificationClass : MADVerifiedLayoutVerificationClassUnbound;
	NSArray<MADVerifiedEntryIdentity *> *entries = [consumedEntries ?: @[]
		sortedArrayUsingComparator:^NSComparisonResult(MADVerifiedEntryIdentity *left, MADVerifiedEntryIdentity *right) {
			return MADVerifiedCompareEntries(left, right);
		}];
	NSMutableData *data = [NSMutableData data];
	MADVerifiedLayoutAppendString(data, 0x01, @"MAD-LAYOUT-CONSUMED-ENTRIES-V1");
	MADVerifiedLayoutAppendString(data, 0x02, classToken);
	MADVerifiedLayoutAppendU64(data, (uint64_t)entries.count);
	for (MADVerifiedEntryIdentity *entry in entries) {
		MADVerifiedLayoutAppendString(data, 0x10, entry.queryIdentifier);
		MADVerifiedLayoutAppendString(data, 0x11, entry.generation);
		MADVerifiedLayoutAppendString(data, 0x12, entry.verificationClass);
		MADVerifiedLayoutAppendString(data, 0x13, entry.rowFileSha256);
		MADVerifiedLayoutAppendU64(data, entry.rowFileBytes);
		MADVerifiedLayoutAppendString(data, 0x14, entry.columnMapSha256);
		MADVerifiedLayoutAppendU64(data, entry.columnMapBytes);
		MADVerifiedLayoutAppendString(data, 0x15, entry.publicationId);
		MADVerifiedLayoutAppendString(data, 0x16, entry.metadataSha256);
		MADVerifiedLayoutAppendString(data, 0x17, entry.rowStorageFormat);
		MADVerifiedLayoutAppendI64(data, (int64_t)entry.rowStorageVersion);
		NSArray<NSString *> *capabilities = [entry.requiredCapabilities sortedArrayUsingSelector:@selector(compare:)];
		MADVerifiedLayoutAppendU64(data, (uint64_t)capabilities.count);
		for (NSString *capability in capabilities) MADVerifiedLayoutAppendString(data, 0x18, capability);
		MADVerifiedLayoutAppendU64(data, (uint64_t)entry.columnContractTokens.count);
		for (NSString *token in entry.columnContractTokens) MADVerifiedLayoutAppendString(data, 0x19, token);
		MADVerifiedLayoutAppendString(data, 0x1a, entry.parameterDeclarationDigest);
		MADVerifiedLayoutAppendString(data, 0x1b, entry.parameterValueFingerprintDigest);
	}
	return [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:data]];
}

@interface MADVerifiedRenderResult : MADDataResult <MADVerifiedRenderResultIdentifying>
- (instancetype)initWithGeneration:(NSString *)generation
							 table:(MADDataTableFast *)table
						   binding:(MADVerifiedRenderBinding *)binding;
@end

@implementation MADVerifiedRenderResult {
	MADVerifiedRenderBinding *_verifiedRenderBinding;
}

- (instancetype)initWithGeneration:(NSString *)generation
							 table:(MADDataTableFast *)table
						   binding:(MADVerifiedRenderBinding *)binding {
	if (self = [super initWithIdentifier:generation
							  dataTable:table
						 rowDatabaseURL:table.rowDatabaseURL
						   columnMapURL:(NSURL * _Nonnull)nil]) {
		_verifiedRenderBinding = binding;
	}
	return self;
}

- (MADVerifiedRenderBinding *)verifiedRenderBinding {
	return _verifiedRenderBinding;
}

@end

@interface MADVerifiedRenderBinding ()
@property (nonatomic, readwrite, strong, nullable) MADVerifiedResultDelivery *delivery;
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *publicationId;
@property (nonatomic, readwrite, copy) NSString *metadataSha256;
@property (nonatomic, readwrite, copy) NSString *verificationClass;
@property (nonatomic, readwrite, copy) NSArray<MADVerifiedEntryIdentity *> *consumedEntryIdentities;
@property (nonatomic, readwrite, strong) MADVerifiedResultView *consumeView;
@property (nonatomic, readwrite, strong, nullable) MADDataTableFast *verifiedTable;
@property (nonatomic, readwrite, weak, nullable) MADDocumentRenderDataSource *datasource;
@property (nonatomic, readwrite) BOOL active;
@property (nonatomic, readwrite, copy, nullable) NSError *failureError;
@end

@implementation MADVerifiedRenderBinding

- (instancetype)initWithDelivery:(MADVerifiedResultDelivery *)delivery
				 queryIdentifier:(NSString *)queryIdentifier
					  generation:(NSString *)generation
				   publicationId:(NSString *)publicationId
				  metadataSha256:(NSString *)metadataSha256
			 verificationClass:(NSString *)verificationClass
		 consumedEntryIdentities:(NSArray<MADVerifiedEntryIdentity *> *)consumedEntryIdentities
					 consumeView:(MADVerifiedResultView *)consumeView
						   table:(MADDataTableFast *)table {
	if (self = [super init]) {
		_delivery = delivery;
		_queryIdentifier = [queryIdentifier copy];
		_generation = [generation copy];
		_publicationId = [publicationId copy];
		_metadataSha256 = [metadataSha256 copy];
		_verificationClass = [verificationClass copy] ?: MADVerifiedLayoutVerificationClassUnbound;
		_consumedEntryIdentities = [consumedEntryIdentities copy] ?: @[];
		_consumeView = consumeView;
		_verifiedTable = table;
	}
	return self;
}

- (BOOL)isActive {
	if (!self.active || self.delivery == nil) return NO;
	MADVerifiedResult *handle = self.delivery.handle;
	return handle != nil && !self.delivery.isClosed && !handle.isClosed && !handle.isInvalidated;
}

- (BOOL)installOnDocument:(id<MADDocumentDataProtocol>)document
					error:(NSError * _Nullable __autoreleasing *)error {
	if (document == nil || ![document conformsToProtocol:@protocol(MADDocumentRenderProtocol)]) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
			@"render_host_unavailable", @"The document cannot render a verified result.", nil);
		return NO;
	}
	id<MADVerifiedRenderHostInspection> host = (id<MADVerifiedRenderHostInspection>)document;
	if (![host respondsToSelector:@selector(renderDataSource)]) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
			@"render_host_unavailable", @"The document cannot render a verified result.", nil);
		return NO;
	}
	MADDocumentRenderDataSource *datasource = [host renderDataSource];
	if (datasource == nil) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
			@"render_host_unavailable", @"The document render source is unavailable.", nil);
		return NO;
	}
	MADVerifiedRenderResult *result = [[MADVerifiedRenderResult alloc] initWithGeneration:self.generation
																				   table:self.verifiedTable
																				 binding:self];
	if (result == nil) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"render_binding_inactive", @"The verified render binding could not be created.", self.generation);
		return NO;
	}
	NSError *installError = nil;
	id<MADVerifiedRenderInstalling> installer = (id<MADVerifiedRenderInstalling>)datasource;
	if (![installer installVerifiedRenderResult:result binding:self error:&installError]) {
		if (error != NULL) *error = installError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"render_binding_inactive", @"The verified render binding could not be installed.", self.generation);
		return NO;
	}
	self.datasource = datasource;
	self.active = YES;
	return YES;
}

- (BOOL)checkOperationalWithError:(NSError * _Nullable __autoreleasing *)error {
	if (!self.isActive || self.delivery == nil || self.verifiedTable == nil) {
		NSError *failure = self.failureError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"render_binding_inactive", @"The verified render binding is no longer active.", self.generation);
		self.failureError = failure;
		if (error != NULL) *error = failure;
		return NO;
	}
	return YES;
}

- (BOOL)revalidateWithError:(NSError * _Nullable __autoreleasing *)error {
	if (!self.isActive || self.delivery == nil || self.verifiedTable == nil) {
		NSError *failure = self.failureError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"render_binding_inactive", @"The verified render binding is no longer active.", self.generation);
		self.failureError = failure;
		if (error != NULL) *error = failure;
		return NO;
	}
	NSError *viewError = nil;
	if (![self.delivery revalidateView:self.consumeView error:&viewError]) {
		NSError *failure = viewError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"entry_not_usable", @"The verified render entry is no longer usable.", self.generation);
		if (self.failureError == nil) self.failureError = failure;
		if (error != NULL) *error = failure;
		return NO;
	}
	MADVerifiedResultEntry *entry = [self.delivery.handle entryForQueryIdentifier:self.queryIdentifier];
	if (entry == nil || entry.contentVerificationState != MADVerifiedResultContentStateVerified ||
		entry.structureState != MADVerifiedResultStructureStateValid || !entry.rowContentVerified) {
		NSError *failure = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"entry_not_usable", @"The verified render entry is no longer usable.", self.generation);
		if (self.failureError == nil) self.failureError = failure;
		if (error != NULL) *error = failure;
		return NO;
	}
	return YES;
}

- (nullable MADReportExportSource *)newExportSourceWithDocument:(id<MADDocumentDataProtocol>)document
														  query:(nullable RptqQuery *)query
														  error:(NSError * _Nullable __autoreleasing *)error {
	if (![self revalidateWithError:error]) return nil;
	if (self.delivery == nil) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"render_binding_inactive", @"The verified render binding is no longer active.", self.generation);
		return nil;
	}
	return [self.delivery newExportSourceForQueryIdentifier:self.queryIdentifier
												  document:document
													 query:query
											   consumeView:self.consumeView
													 error:error];
}

- (void)unbind {
	if (!self.active && self.verifiedTable == nil) return;
	self.active = NO;
	MADDocumentRenderDataSource *datasource = self.datasource;
	self.datasource = nil;
	if (datasource != nil) {
		id<MADVerifiedRenderInstalling> installer = (id<MADVerifiedRenderInstalling>)datasource;
		[installer uninstallVerifiedRenderResultForBinding:self];
	}
	MADDataTableFast *table = self.verifiedTable;
	self.verifiedTable = nil;
	[table closeConnections];
}

- (void)dealloc {
	[self unbind];
}

@end

MADVerifiedRenderBinding *MADVerifiedRenderBindingForObject(id _Nullable object) {
	if (object == nil) return nil;
	id<MADVerifiedRenderHostInspection> host = (id<MADVerifiedRenderHostInspection>)object;
	MADVerifiedRenderBinding *binding = nil;
	if ([host respondsToSelector:@selector(verifiedRenderBinding)]) {
		binding = [host verifiedRenderBinding];
	}
	if (binding == nil && [host respondsToSelector:@selector(renderDataSource)]) {
		MADDocumentRenderDataSource *datasource = [host renderDataSource];
		if (datasource != nil) {
			id<MADVerifiedRenderHostInspection> dsHost = (id<MADVerifiedRenderHostInspection>)datasource;
			if ([dsHost respondsToSelector:@selector(verifiedRenderBinding)]) {
				binding = [dsHost verifiedRenderBinding];
			}
		}
	}
	return [binding isKindOfClass:[MADVerifiedRenderBinding class]] ? binding : nil;
}

BOOL MADVerifiedRenderingSupportsExporterClass(Class _Nullable exporterClass) {
	if (exporterClass == Nil) return NO;
	if (![exporterClass respondsToSelector:@selector(supportsVerifiedRendering)]) return NO;
	Class<MADVerifiedRenderingExporter> cls = (Class<MADVerifiedRenderingExporter>)exporterClass;
	return [cls supportsVerifiedRendering];
}

@implementation MADVerifiedResultDelivery (VerifiedRendering)

- (nullable MADVerifiedRenderBinding *)newRenderBindingForQueryIdentifier:(NSString *)queryIdentifier
																 document:(id<MADDocumentDataProtocol>)document
																	query:(nullable RptqQuery *)query
																	error:(NSError * _Nullable __autoreleasing *)error {
	if (self.isClosed || self.handle == nil || self.handle.isClosed || self.handle.isInvalidated) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"render_binding_inactive", @"The verified result is no longer available.", nil);
		return nil;
	}
	if (queryIdentifier.length == 0 || document == nil) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
			@"render_request_invalid", @"The verified render request is incomplete.", nil);
		return nil;
	}
	RptqDocument *model = document.activeDocumentModel;
	BOOL root = query == nil || (model != nil && [query isLayoutRootInDocument:model]);
	NSString *expectedIdentifier = root ? @"0" : [NSString stringWithFormat:@"%lld", (long long)query.identifier];
	if (![expectedIdentifier isEqualToString:queryIdentifier]) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
			@"render_dependency_mismatch", @"The requested render node does not match the verified selection.", nil);
		return nil;
	}
	MADVerifiedResultEntry *entry = [self.handle entryForQueryIdentifier:queryIdentifier];
	if (entry == nil) {
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
			@"entry_not_found", @"The requested result entry is not part of this verified publication.", nil);
		return nil;
	}
	NSError *viewError = nil;
	MADVerifiedResultView *view = [self consumeViewForQueryIdentifier:queryIdentifier
														 freshContent:YES
																  error:&viewError];
	if (view == nil || !view.mayConsumeRows || view.failureError != nil || view.cancelled ||
		view.structureState != MADVerifiedResultStructureStateValid ||
		view.contentVerificationState != MADVerifiedResultContentStateVerified) {
		NSError *failure = view.failureError ?: viewError ?:
			MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
				@"entry_not_usable", @"The verified render entry is not consumable.", entry.generation);
		if (error != NULL) *error = failure;
		return nil;
	}
	NSError *tableError = nil;
	MADDataTableFast *table = [self.handle newVerifiedTableForQueryIdentifier:queryIdentifier
													 freshContentVerification:NO
																		error:&tableError];
	if (table == nil) {
		if (error != NULL) *error = tableError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"verified_table_load_failed", @"The verified result table could not be loaded.", entry.generation);
		return nil;
	}
	if (![table adoptFreshEpochForVerifiedEntryGeneration:entry.generation]) {
		[table closeConnections];
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"verified_epoch_reuse_refused", @"The verified stream epoch could not be bound to this render operation.", entry.generation);
		return nil;
	}
	int64_t numericIdentifier = root ? 0 : (int64_t)queryIdentifier.longLongValue;
	NSError *validationError = nil;
	if (![MADReportExportSource validateResultTable:table
									queryIdentifier:numericIdentifier
										   document:document
											  error:&validationError]) {
		[table closeConnections];
		if (error != NULL) *error = validationError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorStructuralDamage, @"structural_damage",
			@"column_contract_mismatch", @"The verified result columns do not match the document declaration.", entry.generation);
		return nil;
	}
	MADVerifiedEntryIdentity *identity = [self.handle layoutEntryIdentityForQueryIdentifier:queryIdentifier];
	if (identity == nil || ![identity.verificationClass isEqualToString:MADVerifiedLayoutVerificationClassContentVerified]) {
		[table closeConnections];
		if (error != NULL) *error = MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"entry_identity_unavailable", @"The verified render entry identity is unavailable.", entry.generation);
		return nil;
	}
	NSString *verificationClass = identity.verificationClass;
	MADVerifiedRenderBinding *binding = [[MADVerifiedRenderBinding alloc]
		initWithDelivery:self
		 queryIdentifier:queryIdentifier
			  generation:entry.generation
		   publicationId:self.handle.publicationId
		  metadataSha256:self.handle.metadataSha256
	 verificationClass:verificationClass
 consumedEntryIdentities:@[ identity ]
			 consumeView:view
				   table:table];
	NSError *installError = nil;
	if (![binding installOnDocument:document error:&installError]) {
		[binding unbind];
		if (error != NULL) *error = installError ?: MADVerifiedDeliverySyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
			@"render_binding_inactive", @"The verified render binding could not be installed.", entry.generation);
		return nil;
	}
	return binding;
}

@end
