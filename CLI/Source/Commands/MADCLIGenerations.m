//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIGenerations.m
//  mad
//
//  Thin CLI surface over the shared engine publication receipt service.
//

#import "MADCLIGenerations.h"

#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADQLError.h>
#import <MAD/MADPublication.h>

#import <Foundation/NSData.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSURL.h>
#import <MADFoundation/MADFileSystemPath.h>

NSDictionary<NSString *, id> *MADCLIColumnMapAtURL(NSURL *url) {
	if (url == nil) return nil;
	NSData *data = MADFileSystemReadDataAtPath(url.path, NULL);
	if (data == nil) return nil;
	id plist = [NSPropertyListSerialization propertyListWithData: data
														 options: NSPropertyListImmutable
														  format: NULL
														   error: NULL];
	return [plist isKindOfClass: [NSDictionary class]] ? plist : nil;
}

BOOL MADCLISyncPublicationPath(NSString *path, BOOL directory) {
	return MADPublicationSyncPath(path, directory);
}

BOOL MADCLISyncPublicationParentDirectory(NSString *path) {
	return MADPublicationSyncParentDirectory(path);
}

NSString *MADCLIDocumentFingerprint(NSURL *documentURL, NSError **error) {
	return MADPublicationDocumentFingerprint(documentURL, error);
}

NSString *MADCLIFileSHA256(NSURL *fileURL) {
	return MADPublicationFileSHA256(fileURL);
}

BOOL MADCLIDocumentSupportsGenerationReceipts(id<MADDocumentDataProtocol> document) {
	return MADPublicationDocumentSupportsReceipts(document);
}

@protocol MADCLIPublicationLoadErrorReporting <NSObject>
@property (readonly, nonatomic, strong, nullable) NSError *publicationLoadError;
@end

NSError * _Nullable MADCLIPublicationLoadError(id<MADDocumentDataProtocol> document) {
	if ([document respondsToSelector: @selector(publicationLoadError)]) {
		return [(id<MADCLIPublicationLoadErrorReporting>)document publicationLoadError];
	}
	return nil;
}

NSDictionary<NSString *, NSString *> *MADCLIVerificationObject(NSString *structure, BOOL rowsRead) {
	return @{
		@"structure": structure.length > 0 ? structure : @"none",
		@"rows": rowsRead ? @"read" : @"not-read",
		@"content": @"not-checked",
	};
}

static MADCLIReceiptState MADCLIReceiptStateForShared(MADPublicationReceiptState state) {
	switch (state) {
		case MADPublicationReceiptStateLegacy: return MADCLIReceiptStateLegacy;
		case MADPublicationReceiptStateValid: return MADCLIReceiptStateValid;
		case MADPublicationReceiptStateInvalid: return MADCLIReceiptStateInvalid;
	}
	return MADCLIReceiptStateInvalid;
}

BOOL MADCLIWriteGenerationManifestWithParameters(id<MADDocumentDataProtocol> document,
												 NSString *definitionFingerprint,
												 NSDictionary<NSString *, id> *parameterValues,
												 NSError **error) {
	return MADPublicationWriteReceipt(document, definitionFingerprint, parameterValues, error);
}

BOOL MADCLIWriteGenerationManifest(id<MADDocumentDataProtocol> document,
								   NSString *definitionFingerprint,
								   NSError **error) {
	return MADPublicationWriteReceipt(document, definitionFingerprint, nil, error);
}

NSDictionary *MADCLIReadGenerationManifest(id<MADDocumentDataProtocol> document, NSError **error) {
	NSDictionary *manifest = nil;
	MADCLIReceiptState state = MADCLIReadReceipt(document, &manifest, error);
	return state == MADCLIReceiptStateValid ? manifest : nil;
}

MADCLIReceiptState MADCLIReadReceipt(id<MADDocumentDataProtocol> document,
									 NSDictionary **manifestOut,
									 NSError **error) {
	return MADCLIReceiptStateForShared(MADPublicationReadReceipt(document, manifestOut, error));
}

MADCLIReceiptState MADCLIReadReceiptWithParameters(id<MADDocumentDataProtocol> document,
												   NSDictionary<NSString *, id> *parameterValues,
												   NSDictionary **manifestOut,
												   NSError **error) {
	return MADCLIReceiptStateForShared(MADPublicationReadReceiptWithParameters(document, parameterValues, manifestOut, error));
}

NSArray<NSString *> *MADCLIManifestGenerationTokens(NSDictionary *manifest) {
	return MADPublicationManifestGenerationTokens(manifest);
}

BOOL MADCLIVerifyGenerationWithParameters(NSDictionary *manifest,
										  id<MADDocumentDataProtocol> document,
										  NSString *generation,
										  NSDictionary<NSString *, id> *parameterValues,
										  NSError **error) {
	return MADPublicationVerifyGeneration(manifest, document, generation, parameterValues, error);
}

BOOL MADCLIVerifyGeneration(NSDictionary *manifest,
							id<MADDocumentDataProtocol> document,
							NSString *generation,
							NSError **error) {
	return MADPublicationVerifyGeneration(manifest, document, generation, nil, error);
}

NSURL *MADCLIColumnMapURLForGeneration(NSDictionary *manifest,
									   id<MADDocumentDataProtocol> document,
									   NSString *generation) {
	return MADPublicationColumnMapURLForGeneration(manifest, document, generation);
}

int64_t MADCLIQueryIdentifierForGeneration(NSDictionary *manifest, NSString *generation) {
	return MADPublicationQueryIdentifierForGeneration(manifest, generation);
}

BOOL MADCLIInstallGeneration(id<MADDocumentDataProtocol> document,
							 NSDictionary *manifest,
							 NSString *generation,
							 NSError **error) {
	return MADPublicationInstallGeneration(document, manifest, generation, error);
}

NSDate *MADCLIManifestPublishedAt(NSDictionary *manifest) {
	return MADPublicationManifestPublishedAt(manifest);
}

BOOL MADCLIWritePublicationFormatMarker(id<MADDocumentDataProtocol> document,
										NSString *state,
										NSString *previousFormat,
										NSString *previousStableSha256,
										NSError **error) {
	return MADPublicationWriteFormatMarker(document, state, previousFormat, previousStableSha256, error);
}

NSDictionary<NSString *, id> *MADCLIReadPublicationFormatMarker(id<MADDocumentDataProtocol> document,
																BOOL *exists,
																NSError **error) {
	return MADPublicationReadFormatMarker(document, exists, error);
}

BOOL MADCLICacheHasRetainedModernGeneration(id<MADDocumentDataProtocol> document) {
	return MADPublicationCacheHasRetainedModernGeneration(document);
}


@interface MADCLIGenerationPins ()
@property (nonatomic, strong) NSMutableArray<MADPublicationPin *> *pins;
@end

@implementation MADCLIGenerationPins

- (instancetype)init {
	if (self = [super init]) {
		_pins = [NSMutableArray array];
	}
	return self;
}

- (BOOL)pinGeneration:(NSString *)generation
	 inCacheDirectory:(NSURL *)cacheDirectory
		alreadyLocked:(BOOL)alreadyLocked
				error:(NSError **)error {
	if (generation.length == 0 || !MADPublicationTokenIsUUID(generation)) return YES;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: generation
											  inCacheDirectory: cacheDirectory
												 alreadyLocked: alreadyLocked
														 error: error];
	if (pin == nil) return NO;
	[self.pins addObject: pin];
	return YES;
}

- (void)releaseAll {
	for (MADPublicationPin *pin in self.pins) {
		[pin releasePin];
	}
	[self.pins removeAllObjects];
}

- (void)dealloc {
	[self releaseAll];
}

@end
