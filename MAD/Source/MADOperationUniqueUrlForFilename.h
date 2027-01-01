//
//  MADOperationUniqueUrlForFilename.h
//  MAD Designer
//
//  Created by Michael Thomason on 3/27/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADDesigner_MADOperationUniqueUrlForFilename_h
#define MADDesigner_MADOperationUniqueUrlForFilename_h

#import <MADFoundation/MADOperation.h>

@protocol MADOperationUniqueUrlForFilenameProtocol <NSObject>
	- (NSURL *)uniqueUrl;
@end

/// Resolves a filename suggestion by checking the directory.  It reserves
/// nothing and creates nothing; a concurrent operation may claim the suggested
/// path before the creator runs.  The document creation operation acquires the
/// destination exclusively when it saves, so the suggestion is never treated
/// as an authorization to replace an existing file.
@interface MADOperationUniqueUrlForFilename : MADOperation
	<MADOperationUniqueUrlForFilenameProtocol>

@property (nonatomic, copy, readonly) NSURL *uniqueUrl;

- (instancetype)initWithDesiredFilename:(NSString *)filename pathExtension:(NSString *)pathExtension
				  andDocumentsDirectory:(NSURL *)documentsDirectory;

@end

#endif
