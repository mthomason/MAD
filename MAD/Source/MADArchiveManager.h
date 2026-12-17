//
//  MADArchiveManager.h
//  MAD
//
//  Created by Michael Thomason on 6/24/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MADArchiveManager_h
#define Reports_MADArchiveManager_h

#import <Foundation/NSObject.h>

@class NSURL;
@class NSError;
@class NSString;

/// Errors raised by container reading and writing.  Container version and
/// required-capability refusals use MADFileFormatErrorDomain.
extern NSString * const MADArchiveErrorDomain;

typedef NS_ENUM(NSInteger, MADArchiveError) {
	MADArchiveErrorInvalidInput = 1,
	MADArchiveErrorUnreadable = 2,
	MADArchiveErrorInvalidArchive = 3,
	MADArchiveErrorUnsupportedContent = 4,
	MADArchiveErrorWriteFailed = 5,
};

@interface MADArchiveManager : NSObject

- (instancetype)initWithFileWrapperURL:(NSURL *)fileWrapper archiveURL:(NSURL *)archive;
- (BOOL)archive:(BOOL)overwrite;

/// Like -archive:, but reports why the document could not be written.  A failed
/// save leaves the previous archive byte-for-byte intact.
- (BOOL)archive:(BOOL)overwrite error:(NSError * __autoreleasing *)error;
- (BOOL)unarchive;

/// Like -unarchive, but an unsupported container version fills `error` with the
/// upgrade message instead of looking like an unreadable archive.
///
/// Extraction stages into a private sibling directory and installs it by moving
/// an existing destination aside and then moving the staged directory into place.
/// That is a two-rename replacement, not a single atomic directory exchange: an
/// interruption between the moves can leave the destination absent and the old
/// directory at a `.mbk-*` sibling.  The destination is a disposable extracted
/// working copy (recreated from the durable archive), not the user's `.mad` file;
/// the archive's own save path is the separate atomic file replacement.
- (BOOL)unarchiveWithError:(NSError * __autoreleasing *)error;

/// Whether the store was checkpointed before archiving, recorded as bit 0 of the v1
/// header's flags.  The caller decides this and sets it before -archive:.
@property (nonatomic, assign) BOOL checkpointed;

/// Write an archive whose bytes depend on nothing but its members: a fixed
/// modification time (MADArchiveReproducibleModificationTime), owner and group 0, and
/// a sorted member walk.  Off by default -- an ordinary save keeps recording the real
/// metadata -- and set before -archive:, the way -checkpointed is.  Two archives of
/// the same members are then equal on any machine and on either platform, which is
/// what the user's .mad byte-identity requirement needs (docs/project/registers/BUGS.md, that entry).
@property (nonatomic, assign) BOOL reproducible;

/// YES when the document is composed: the archive is written as container 1.1 and
/// carries a versioned requirements record declaring `query-composition`.  Set
/// before -archive:, the way -checkpointed is.
@property (nonatomic, assign) BOOL composed;

/// YES when the document carries a revision-5 structured MADQL definition: the
/// archive is written as container 1.1 and the requirements record declares
/// `madql-definition` (and `query-composition` when composed).  Set before
/// -archive:, the way -checkpointed is.
@property (nonatomic, assign) BOOL madql;

/// YES when the stored MADQL definition uses language version 2 features: the
/// requirements record also declares `madql-extended`.  Set before -archive:.
@property (nonatomic, assign) BOOL madqlExtended;

/// YES when the document contains a field-backed PNG image element: the
/// requirements record declares `field-image-png`.  Independent of
/// -canonicalBarcode.  Set before -archive:.
@property (nonatomic, assign) BOOL fieldImage;

/// YES when the document contains a canonical-payload barcode element: the
/// requirements record declares `barcode-canonical-payload`.  Independent of
/// -fieldImage.  Set before -archive:.
@property (nonatomic, assign) BOOL canonicalBarcode;

/// Reads the requirements record in the (already-extracted) file wrapper and
/// checks every required capability against this build.  A missing or malformed
/// record, or an unknown required capability, fills `error`.  Called by
/// -unarchiveWithError: for a 1.1 container.
- (BOOL)checkRequirementsWithError:(NSError * __autoreleasing *)error;

@end

#endif
