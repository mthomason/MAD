//
//  MADThumbnailView.m
//  MADExplorer
//
//  Created by Michael Thomason on 6/23/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADThumbnailView.h"
#import <UIKit/UIImage.h>
#import <MADFileManager/MADMetaData.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSDate.h>

static NSString * const MADImageBlank = @"UIImageDocumentBlank";

@interface MADThumbnailView ()
@property (nonatomic, copy, nullable) NSString *thumbnailAbsolutePath;
@property (nonatomic, copy, nullable) NSDate *lastChangeDate;
@end

@implementation MADThumbnailView {
	NSUInteger _thumbnailLoadGeneration;
}

- (instancetype)initWithCoder:(NSCoder *)aDecoder {
	if (self = [super initWithCoder:aDecoder]) {
		self.contentMode = UIViewContentModeScaleAspectFit;
	}
	return self;
}

- (void)setThumbnailToDefault {
	self.thumbnailAbsolutePath = nil;
	self.lastChangeDate = nil;
	NSUInteger generation = ++_thumbnailLoadGeneration;
	MADThumbnailView * __weak weakself = self;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		UIImage *result = [UIImage imageNamed:MADImageBlank];
		dispatch_async(dispatch_get_main_queue(), ^{
			MADThumbnailView *sself = weakself;
			if (sself && sself->_thumbnailLoadGeneration == generation) {
				sself.image = result;
				[sself setNeedsDisplay];
			}
		});
	});
}

- (void)setThumbnailPath:(NSString * _Nonnull)path {

	// The thumbnail URL is stable for a document, but the file behind it is
	// rewritten by the viewer's page view.  Comparing the path alone skipped
	// that rewrite and left the cell showing its old (often blank) image; the
	// modification date is what tells the two writes apart.
	NSDictionary <NSFileAttributeKey, id> *attributes =
		[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
	NSDate *modificationDate = attributes[NSFileModificationDate];
	BOOL samePath = (_thumbnailAbsolutePath != nil && [_thumbnailAbsolutePath isEqualToString:path]);
	BOOL sameDate = (modificationDate != nil && [self.lastChangeDate isEqual:modificationDate]);
	if (samePath && sameDate) return;

	_thumbnailAbsolutePath = [path copy];
	self.lastChangeDate = modificationDate;
	NSString *thumbnailPath = [path copy];
	NSUInteger generation = ++_thumbnailLoadGeneration;
	MADThumbnailView * __weak weakself = self;

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{

		UIImage *thumbnail = [[UIImage alloc] initWithContentsOfFile:thumbnailPath];
		if (!thumbnail) {
			thumbnail = [UIImage imageNamed:MADImageBlank];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			MADThumbnailView *sself = weakself;
			if (!sself || sself->_thumbnailLoadGeneration != generation) return;
			sself.image = thumbnail;
			[sself setNeedsDisplay];
		});
	});
}

- (void)setThumbnailURL:(NSURL * _Nullable)URL {
	// A thumbnail is optional derived content.  Read it only when the managed
	// cache file is owner-private; a failed preparation/validation yields the
	// safe placeholder instead of reading an unvalidated cache path.
	if (URL == nil || !URL.isFileURL ||
		![MADPrivateStorage managedDirectoryIsPrivateAtURL:URL.URLByDeletingLastPathComponent] ||
		![MADPrivateStorage managedFileIsPrivateAtURL:URL]) {
		[self setThumbnailToDefault];
		return;
	}
	NSString *path = URL.path;
	if (!path) [self setThumbnailToDefault];
	else [self setThumbnailPath:path];
}

- (void)prepareForReuse {
	++_thumbnailLoadGeneration;
	self.image = nil;
	self.thumbnailAbsolutePath = nil;
	self.lastChangeDate = nil;
}

@end
