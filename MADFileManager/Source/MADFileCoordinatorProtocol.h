//
//  MADFileCoordinatorProtocol.h
//  MADFileManager
//
//  Created by Michael Thomason on 5/24/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADFileCoordinatorProtocol_h
#define MADFileCoordinatorProtocol_h

@protocol MADFileCoordinatorDelegate;

@protocol MADFileCoordinatorProtocol <NSObject>

@property (nonatomic, readwrite, weak) id <MADFileCoordinatorDelegate> delegate;
@property (nonatomic, readwrite, copy) NSURL *documentsDirectory;

- (void)refresh;
- (void)startQuery;
- (void)stopQuery;
- (void)removeFileAtURL:(NSURL *)URL;
- (void)duplicateFileAtURL:(NSURL *)URL;
- (void)renameFileAtURL:(NSURL *)URL toName:(NSString *)name;
- (void)createURLWithName:(NSString *)name
				extention:(NSString *)extention
				fileGroup:(NSString *)fileGroup;
- (BOOL)canCreateFileWithName:(NSString *)name extention:(NSString *)extention
					fileGroup:(NSString *)fileGroup;

@end

#endif /* MADFileControllerProtocol_h */
