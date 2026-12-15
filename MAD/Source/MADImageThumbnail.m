//
//  UIImage+MADDocument.m
//  MAD
//
//  Created by Michael Thomason on 6/4/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import "MADImageThumbnail.h"
#import <UIKit/UIGraphics.h>
#import <UIKit/UITraitCollection.h>

#import <MADCocoaExtensions/CGGeometry+Extras.h>
#import <MADCocoaExtensions/MTMath.h>

#import "MADocument.h"
#import "MADPrintPageRenderer.h"
#import <MADFoundation/madlog.h>
#import "MADReportFormatter.h"
#import <MADSqlite3/MADDataTableFast.h>
#import "MTPaper.h"

static inline CGRect imageSizeForPaperSize(CGSize paperSize);
static inline CGRect imageSizeForPaperSize(CGSize paperSize) {
	return MADRectOfSize(CGSizeMake((MADFloat_1024 * paperSize.width) / MADFloat_1024,
									(MADFloat_1024 * paperSize.height) / MADFloat_1024));
}

__attribute__((unused)) static inline CGFloat cornerRadiusForHorizontalSizeClass(UIUserInterfaceSizeClass sc);
__attribute__((unused)) static inline CGFloat cornerRadiusForHorizontalSizeClass(UIUserInterfaceSizeClass sc) {
	return sc == UIUserInterfaceSizeClassRegular ? 10.0000f : 5.0000f;
}

@implementation MADImageThumbnail

+ (instancetype)newImageThumbnailWithRenderer:(MADPrintPageRenderer *)printPageRenderer {
	id thumbnail = [self newImageThumbnailWithRect: imageSizeForPaperSize([MTPaper sizeForType: MTPaperTypeLetter])
											  size: MADFloat_1024
										zoomEffect: NO
									  squareEffect: YES
										cornerSize: 0.0000f
											 scale: 1.0000f
							  andPrintPageRenderer: printPageRenderer];
	return thumbnail;
}

+ (instancetype)newImageThumbnailWithDocument:(MADocument *)document {

	MADPrintPageRenderer *printPageRenderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
	id thumbnail = [self newImageThumbnailWithRect: imageSizeForPaperSize([MTPaper sizeForType: MTPaperTypeLetter])
											  size: MADFloat_1024
										zoomEffect: NO
									  squareEffect: YES
										cornerSize: 0.0000f
											 scale: 1.0000f
							  andPrintPageRenderer: printPageRenderer];
	return thumbnail;
}

+ (instancetype)newImageThumbnailWithRect: (CGRect)rect
									 size: (CGFloat)size
							   zoomEffect: (BOOL)zoomEffect
							 squareEffect: (BOOL)squareEffect
							   cornerSize: (CGFloat)cornerSize
									scale: (CGFloat)scale
					 andPrintPageRenderer: (MADPrintPageRenderer *)printPageRenderer {
	
	size = size * scale;
	cornerSize = cornerSize * scale;
	CGFloat imageSizeWidth = (size * rect.size.width) / rect.size.height;
	CGRect zoomRect = CGRectMake(CGPointZero.x, CGPointZero.y, imageSizeWidth, size);
	CGRect pathRect = CGRectMake(zoomRect.origin.x, zoomRect.origin.y,
								 zoomRect.size.width/scale, zoomRect.size.height/scale);
	CGFloat startPointY = pathRect.origin.y + pathRect.size.height;
	CGPoint startPoint = CGPointMake(pathRect.origin.x, startPointY);
	CGPoint topRightPoint = CGPointMake(pathRect.origin.x + pathRect.size.width, pathRect.origin.y);
	CGPoint bottomRightPoint = CGPointMake(pathRect.origin.x + pathRect.size.width, startPointY);
	
	UIGraphicsBeginImageContextWithOptions(rect.size, NO, 0.0000f);
	
	CGContextRef context = UIGraphicsGetCurrentContext();
	
	if (zoomEffect) {
		CGMutablePathRef cornerPath = CGPathCreateMutable();
		CGPathMoveToPoint(cornerPath, NULL, startPoint.x, startPoint.y);
		CGPathAddLineToPoint(cornerPath, NULL, pathRect.origin.x, pathRect.origin.y);
		CGPathAddLineToPoint(cornerPath, NULL, topRightPoint.x, topRightPoint.y);
		CGPathAddLineToPoint(cornerPath, NULL, bottomRightPoint.x, bottomRightPoint.y - cornerSize);
		CGPathAddLineToPoint(cornerPath, NULL, bottomRightPoint.x - cornerSize, bottomRightPoint.y);
		CGPathAddLineToPoint(cornerPath, NULL, startPoint.x, startPoint.y);
		CGContextAddPath(context, cornerPath);
		CGContextClosePath (context);
		CGContextClip(context);
		CGPathRelease(cornerPath);
	}
	
	id croppedImage;
	
	@autoreleasepool {

		CGContextSaveGState(context);

		// Page one, so a single-page document has a cover and not a blank canvas; the
		// renderer's page loop is zero-based.
		NSError *renderError = nil;
		BOOL drew = [printPageRenderer drawPageAtIndex:0
												inRect:rect
						  withTransparentBackground:NO
												 error:&renderError];
		CGContextRestoreGState(context);
		if (!drew) {
			os_log_error(GetMadLog(), "MADImageThumbnail: page render failed: %@", renderError);
			UIGraphicsEndImageContext();
			return nil;
		}
		
		UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
		CGImageRef imageRef = CGImageCreateWithImageInRect(image.CGImage, zoomEffect ? zoomRect : rect);
		croppedImage = [UIImage imageWithCGImage:imageRef];
		CGImageRelease(imageRef);
		UIGraphicsEndImageContext();
		
		if (squareEffect) {
			croppedImage = [self newImageMadeSquare:croppedImage];
		}
		
		image = nil;

	}
	return croppedImage;
}

+ (instancetype)newImageMadeSquare:(UIImage *)source NS_RETURNS_NOT_RETAINED {
	CGSize size = CGSizeMake(MAX(source.size.width, source.size.height),
							 MAX(source.size.width, source.size.height));
	// Transparent padding: the opaque white page keeps its portrait paper
	// silhouette against the cell background.
	UIGraphicsBeginImageContextWithOptions(size, NO, 1.0000f);
	CGRect rect = CGRectMake(CGPointZero.x + ((size.width - source.size.width) / 2.0000f),
							 CGPointZero.x + ((size.height - source.size.height) / 2.0000f),
							 source.size.width, source.size.height);
	[source drawInRect:rect blendMode:kCGBlendModeNormal alpha:1.0000f];
	CGContextRef context = UIGraphicsGetCurrentContext();
	UIColor *clearColor = [UIColor clearColor];
	CGContextSetStrokeColorWithColor(context, clearColor.CGColor);
	CGContextStrokeRectWithWidth(context, rect, 1.0000f);
	id result =  UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	return result;
}

@end
#endif
