//
//  MADConstants.h
//  MAD
//
//  Created by Michael Thomason on 4/2/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADDesigner_Constants_h
#define MADDesigner_Constants_h

#import <stdint.h>
#import <Foundation/NSObjCRuntime.h>

@class NSString;
@class NSError;
@class NSData;
@class NSURL;

extern NSString * const MADFileExtentionMobleApplicationDocumentArchive;
extern NSString * const MADFileExtentionMobleApplicationDocument;
extern NSString * const MADTrademark;

/// The required-capability a composed document declares (see the requirements
/// record the archive manager writes for container 1.1).
extern NSString * const MADDocumentCapabilityQueryComposition;

/// The required capability a document carrying the revision-5 structured MADQL
/// definition declares.  A build that does not know this capability refuses the
/// document before opening the store, so an older reader can never ignore or
/// strip the extension.
extern NSString * const MADDocumentCapabilityMADQL;
/// Required by documents whose revision-5 MADQL definition uses language
/// version 2 features (set operations, scalar functions, CAST, remainder).
extern NSString * const MADDocumentCapabilityMADQLExtended;

/// Required by documents containing a field-backed PNG image element (a Data
/// Field shown as Image (PNG)).  Independent of the canonical barcode
/// capability; an older capability-aware reader refuses either.
extern NSString * const MADDocumentCapabilityFieldImagePNG;

/// Required by documents containing a barcode element whose encoder inputs use
/// the canonical machine-payload policy.  Independent of the field-image
/// capability.
extern NSString * const MADDocumentCapabilityCanonicalBarcode;

// The `.mad` v1 header, per docs/project/MAD_FORMAT.md section 7.1: a fixed 16 bytes ahead of the
// bzip2 stream, so a document is identified by content rather than by its extension.
extern const uint8_t MADFileFormatMagic[8];		// "MADFILE\0"
extern const uint16_t MADFileFormatMajorVersion;	// 1
extern const uint16_t MADFileFormatMinorVersion;	// 0 (ordinary reports)
extern const uint16_t MADFileFormatCompositionMinorVersion;	// 1 (composed reports)
#define MADFileFormatHeaderLength 16u

extern NSString * const MADFileFormatErrorDomain;

/// YES for a v0 document (no magic header), the current 1.0 header, and any 1.x
/// whose minor is no newer than this build's.  A newer major or minor fills
/// `error` with an upgrade message.  The header is 16 bytes: 8 magic bytes, two
/// little-endian version words, then four flag bytes.
extern BOOL MADFileFormatHeaderIsSupported(const uint8_t *bytes,
										   NSUInteger length,
										   NSError * __autoreleasing *error);

/// Reads at most the first 16 bytes of the file at `url` through one bounded
/// handle; returns nil with an error when the file cannot be opened or read.
/// This is the one header read the archive manager and the CLI share.
extern NSData * _Nullable MADFileFormatReadHeaderAtURL(NSURL *url,
													   NSError * _Nullable * _Nullable error);

#endif
