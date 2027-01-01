//
//  MADQueryBuilderAdvancedViewController.m
//  Reports
//
//  Created by Michael Thomason on 2/14/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADQueryVisualizationViewController.h"
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/madlog.h>
#import "AppDelegate.h"
#import "MADConnectorView.h"
#import "MADQueryTableViewController.h"
#import "MADAffineTransformSwing.h"
#import "NSLayoutConstraint+QueryVisualization.h"
#import "MADHierarchicalChildViewDefination.h"
#import "MADGestureRecognizerAnchorPoint.h"
#import "MADQueryVisualizationSchemaPresentationController.h"
#import "MADQueryVisualizationContentView.h"
#import "MADQueryVisualizationScrollView.h"
#import "MADQueryVisualizationSchemaView.h"
#import "MADQueryVisualizationSchemaDelegate.h"
#import "MADQueryVisualizationCacheManager.h"
#import "MADQueryVisualizationModel.h"
#import "MADHierarchicalDisplayModel.h"
#import "MADLayoutConstraint.h"

#import <MADDataStructures/MTPair.h>
#import <MADDataStructures/MTVertex.h>
#import <MADDataStructures/MTLinkedList.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADAPI/MADViewControllerStandardProtocol.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>
#import <MAD/MADocument.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/MADModelDocument.h>
#import <MAD/MADModelDatabase.h>
#import <MAD/MADModelQuery.h>
#import <MAD/MADModelQueryTable.h>
#import <MAD/MADModelQueryLink.h>
#import <MAD/MADModelTable.h>
#import <MAD/MADModelField.h>
#import <MAD/MADModelQueryField.h>
#import <MAD/MADTableFieldIdentifier.h>

#import <UIKit/UIScreen.h>
#import <UIKit/UIWindow.h>
#import <UIKit/UIStoryboard.h>
#import <UIKit/UIPopoverController.h>
#import <UIKit/UIPanGestureRecognizer.h>

/*
#import <UIKit/UIDynamicAnimator.h>
#import <UIKit/UIGravityBehavior.h>
#import <UIKit/UICollisionBehavior.h>
#import <UIKit/UIDynamicItemBehavior.h>
#import <UIKit/UISnapBehavior.h>
#import <UIKit/UIAttachmentBehavior.h>
*/

#import <QuartzCore/CALayer.h>

typedef void(^MTBlockResultVoid)(void);

typedef UIViewController <MADManagedObjectViewProtocol, MADHierarchicalGroupingNodeProtocol> MADHierarchicalChildController;
typedef NSMutableDictionary <NSNumber *, MADHierarchicalChildController *> MADMutableMapHierarchicalChildControllers;

@interface MADQueryVisualizationViewController () <UIGestureRecognizerDelegate, UIPopoverControllerDelegate, MADQueryVisualizationSchemaPresentationDelegate, MADQueryVisualizationSchemaDelegate, MADViewControllerStandardProtocol>

@property (nonatomic, strong) MADQueryVisualizationCacheManager *cacheManager;
@property (nonatomic, strong) MADMutableMapHierarchicalChildControllers *controllersByObjectID;
@property (nonatomic, strong) NSMutableDictionary <NSNumber *, MADConnectorView *> *connectionViewsByObjectID;
@property (nonatomic, strong) NSMutableDictionary <NSNumber *, NSDictionary <NSString *, NSLayoutConstraint *> *> *constraints;
@property (nonatomic, strong) NSMutableSet <NSNumber *> *rootTables;

@property (nonatomic, weak) IBOutlet UIView *backgroundContainer;
@property (nonatomic, strong) MADQueryVisualizationScrollView *scrollView;

@property (nonatomic, copy) NSURL *localCacheFileURL;

@property (nonatomic, readonly) MADQueryVisualizationContentView *contentView;

/*
 @property (strong, nonatomic) UIDynamicAnimator *dynamicAnimator;
 @property (strong, nonatomic) UIGravityBehavior *gravityBehavior;
 @property (strong, nonatomic) UICollisionBehavior *collisionBehavior;
 @property (strong, nonatomic) UIDynamicItemBehavior *itemBehavior;
 @property (strong, nonatomic) NSMutableDictionary<NSNumber *, UISnapBehavior *> *snapBehaviors;
 @property (strong, nonatomic) NSMutableDictionary<NSNumber *, UIAttachmentBehavior *> *attachmentBehaviors;
 */

@end

static inline MADDirection directionHorizontal(CGPoint, CGPoint);
static inline CGPoint MADPointInsertTable(CGFloat, NSUInteger);

static NSString * const keyCenterX = @"x";
static NSString * const keyCenterY = @"y";
static NSString * const keyWidth   = @"w";
static NSString * const keyHeight  = @"h";

static inline MADDirection directionHorizontal(CGPoint l, CGPoint r) {
	return l.x < r.x ? MADDirectionLeft : MADDirectionRight;
}

static inline CGPoint MADPointInsertTable(CGFloat viewHeight, NSUInteger tableCount) {
	return CGPointMake(CGPointZero.x + 300.0, viewHeight / (CGFloat)(tableCount + 2) * (CGFloat)(tableCount + 1));
}

@implementation MADQueryVisualizationViewController
@synthesize document = _document;

#pragma mark -
#pragma mark Static functions and keys

+ (instancetype)newQueryVisualizationViewController:(MADocument *)document {
	id controller = [[UIStoryboard storyboardWithName: @"MADQuery" bundle: [NSBundle mainBundle]] instantiateViewControllerWithIdentifier: @"MADStoryboardIDQueryVisulization"];
	[controller setDocument: document];
	return controller;
}

#pragma mark -
#pragma mark NSObject

- (void)dealloc {
	[_controllersByObjectID removeAllObjects];
	[_connectionViewsByObjectID removeAllObjects];
	[_rootTables removeAllObjects];
	[_constraints removeAllObjects];
	
	MADModelQuery *firstQuery = _document.documentModel.firstQuery;
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: MADNotificationQueryLinkDelete
												  object: firstQuery];
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: MADNotificationQueryTableDelete
												  object: firstQuery];
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: MADNotificationQueryLinkInsert
												  object: firstQuery];
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: MADNotificationQueryTableInsert
												  object: firstQuery];
}

- (instancetype)initWithCoder:(NSCoder *)aDecoder {
	if (self = [super initWithCoder:aDecoder]) {
		
		MADMutableMapHierarchicalChildControllers *controllersByObjectID = [[NSMutableDictionary alloc] init];
		self.controllersByObjectID = controllersByObjectID;
		
		NSMutableDictionary <NSNumber *, MADConnectorView *> *connectionViewsByObjectID = [[NSMutableDictionary alloc] init];
		self.connectionViewsByObjectID = connectionViewsByObjectID;
		
		NSMutableSet <NSNumber *> *rootTables = [[NSMutableSet alloc] init];
		self.rootTables = rootTables;
		
		NSMutableDictionary <NSNumber *, NSDictionary <NSString *, NSLayoutConstraint *> *> *constraints;
		constraints = [[NSMutableDictionary alloc] init];
		self.constraints = constraints;
		
	}
	return self;
}

/*

#pragma mark -
#pragma mark UIKit Dynamics Setup

- (void)setupPhysics {
	self.dynamicAnimator = [[UIDynamicAnimator alloc] initWithReferenceView:self.contentView];
	
	self.gravityBehavior = [[UIGravityBehavior alloc] init];
	[self updateGravityDirection];
	[self.dynamicAnimator addBehavior:self.gravityBehavior];
	
	self.collisionBehavior = [[UICollisionBehavior alloc] init];
	self.collisionBehavior.collisionMode = UICollisionBehaviorModeEverything;
	// self.collisionBehavior.translatesReferenceBoundsIntoBoundary = YES; // Keep items inside bounds
	[self.dynamicAnimator addBehavior:self.collisionBehavior];
	
	self.itemBehavior = [[UIDynamicItemBehavior alloc] init];
	self.itemBehavior.elasticity = 0.2;
	self.itemBehavior.resistance = 0.4;
	self.itemBehavior.density = 0.8;
	self.itemBehavior.allowsRotation = NO;
	[self.dynamicAnimator addBehavior:self.itemBehavior];
	
	self.snapBehaviors = [NSMutableDictionary new];
	self.attachmentBehaviors = [NSMutableDictionary new];
}

- (void)updateGravityDirection {
	if (!self.view) return;
	UIUserInterfaceLayoutDirection direction = [UIView userInterfaceLayoutDirectionForSemanticContentAttribute:
												self.view.semanticContentAttribute];
	CGFloat angle = (direction == UIUserInterfaceLayoutDirectionRightToLeft) ? M_PI : 0;
	[self.gravityBehavior setAngle:angle magnitude:0.05];
}

*/

#pragma mark -
#pragma mark UIContainerViewController Callbacks

- (BOOL)shouldAutomaticallyForwardAppearanceMethods {
	return NO;
}

- (void)willMoveToParentViewController:(nullable UIViewController *)parent {
	[super willMoveToParentViewController:parent];
}

- (void)didMoveToParentViewController:(nullable UIViewController *)parent {
	[super didMoveToParentViewController:parent];
}

#pragma mark -
#pragma mark UIContentContainer

- (CGSize)sizeForChildContentContainer:(id <UIContentContainer>)container
			   withParentContainerSize:(CGSize)parentSize {
	return CGSizeMake(MADSchemaViewDefaultWidth, MADSchemaViewDefaultHeight);
}

- (void)willTransitionToTraitCollection:(UITraitCollection *)newCollection
			  withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
	[super willTransitionToTraitCollection:newCollection withTransitionCoordinator:coordinator];
}

- (void)viewWillTransitionToSize:(CGSize)size
	   withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
	[super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];

	if (CGSizeEqualToSize(size, self.view.bounds.size)) return;
	
	for (UIViewController *subviewController in self.childViewControllers) {
		[self didMoveFieldRect: subviewController animated: YES];
	}
	
	[coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull __unused context) {
		[self.view setNeedsDisplay];
	} completion:nil];
	
}

#pragma mark -
#pragma mark Overrides

- (MADQueryVisualizationContentView *)contentView {
	return self.scrollView.contentView;
}

#pragma mark -
#pragma mark MADQueryVisualizationSchemaPresentationDelegate

- (CGRect)frameOfItemWithObjectID:(int64_t)objectID {
	MADHierarchicalChildViewDefination *tableDefination;
	tableDefination = [self.cacheManager.cacheData tableDefinationForObjectID:objectID];
	return CGRectMake(tableDefination.center.x - MADSchemaViewDefaultWidth / 2, tableDefination.center.y - MADSchemaViewDefaultHeight / 2,
					  MADSchemaViewDefaultWidth, MADSchemaViewDefaultHeight);
}

- (void)setDocument:(MADocument *)document {
	if (document != nil && _document != document) {
		_document = document;
	}
}

#pragma mark -
#pragma mark UIViewController

- (void)viewDidLoad {
	[super viewDidLoad];
	
	self.definesPresentationContext = YES;
	
	BOOL isRetnaDisplay = UIScreen.mainScreen.scale > 1.0;
	self.backgroundContainer.layer.borderWidth = isRetnaDisplay ? 0.5 : 1.0;
	self.backgroundContainer.backgroundColor = [UIColor clearColor];
	self.backgroundContainer.opaque = NO;
	self.backgroundContainer.autoresizesSubviews = NO;
	self.view.opaque = YES;
	
	MADQueryVisualizationScrollView *scrollView = [[MADQueryVisualizationScrollView alloc] initWithFrame:self.backgroundContainer.bounds];
	scrollView.backgroundColor = [UIColor systemGroupedBackgroundColor];
	[self.backgroundContainer addSubview:scrollView];
	
	NSDictionary <NSString *, __kindof UIView *> *viewDictionary = [[NSDictionary alloc] initWithObjectsAndKeys:scrollView, @"sv", _backgroundContainer, @"bg", nil];

	NSMutableArray <NSLayoutConstraint *> *backgroundContainerConstraints = [[NSMutableArray alloc] init];
	[backgroundContainerConstraints addObjectsFromArray:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|[bg]|" options:0 metrics:0 views:viewDictionary]];
	[backgroundContainerConstraints addObjectsFromArray:[NSLayoutConstraint constraintsWithVisualFormat:@"V:|[bg]|" options:0 metrics:0 views:viewDictionary]];
	[self.view addConstraints:backgroundContainerConstraints];

	NSMutableArray <NSLayoutConstraint *> *backgroundContainerScrollViewConstraints = [[NSMutableArray alloc] init];
	[backgroundContainerScrollViewConstraints addObjectsFromArray:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|[sv]|" options:0 metrics:0 views:viewDictionary]];
	[backgroundContainerScrollViewConstraints addObjectsFromArray:[NSLayoutConstraint constraintsWithVisualFormat:@"V:|[sv]|" options:0 metrics:0 views:viewDictionary]];
	[self.backgroundContainer addConstraints:backgroundContainerScrollViewConstraints];
	
	self.scrollView = scrollView;
	
	//[self setupPhysics];
}

- (void)viewWillAppear:(BOOL)animated {
	[super viewWillAppear:animated];
	
	MADocument *document = self.document;
	RptqStoreContext *managedObjectContext = document.documentModel.managedObjectContext;
	MADModelQuery *firstQuery = document.documentModel.firstQuery;
	[[NSNotificationCenter defaultCenter] addObserver: self
											 selector: @selector(deleteQueryLink:)
												 name: MADNotificationQueryLinkDelete
											   object: firstQuery];

	[[NSNotificationCenter defaultCenter] addObserver: self
											 selector: @selector(deleteQueryTable:)
												 name: MADNotificationQueryTableDelete
											   object: firstQuery];
	
	[[NSNotificationCenter defaultCenter] addObserver: self
											 selector: @selector(handleInsertQueryLink:)
												 name: MADNotificationQueryLinkInsert
											   object: firstQuery];
	
	[[NSNotificationCenter defaultCenter] addObserver: self
											 selector: @selector(insertQueryTable:)
												 name: MADNotificationQueryTableInsert
											   object: firstQuery];
	
	[[NSNotificationCenter defaultCenter] addObserver: self
											 selector: @selector(managedObjectContextWillSave:)
												 name: RptqStoreContextWillSaveNotification
											   object: managedObjectContext];
	
	[[NSNotificationCenter defaultCenter] addObserver: self
											 selector: @selector(managedObjectContextDidSave:)
												 name: RptqStoreContextDidSaveNotification
											   object: managedObjectContext];
}

- (void)viewDidAppear:(BOOL)animated {
	[super viewDidAppear:animated];
	[self redraw: animated];
	if (animated) [self.scrollView flashScrollIndicators];
}

- (void)viewWillDisappear:(BOOL)animated {
	[super viewWillDisappear:animated];
	[self clearScreen];

	RptqStoreContext *managedObjectContext = self.document.documentModel.managedObjectContext;
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: RptqStoreContextWillSaveNotification
												  object: managedObjectContext];
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: RptqStoreContextDidSaveNotification
												  object: managedObjectContext];
}

- (void)viewDidDisappear:(BOOL)animated {
	[super viewDidDisappear:animated];

	[self.connectionViewsByObjectID removeAllObjects];
	[self.controllersByObjectID removeAllObjects];
	[self.rootTables removeAllObjects];
}

- (void)viewWillLayoutSubviews {
	[super viewWillLayoutSubviews];
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
	for (UIViewController *subviewController in self.childViewControllers) {
		[self didMoveFieldRect:subviewController animated:NO];
	}
	
	// Update all connectors
	for (NSNumber *linkID in self.connectionViewsByObjectID.allKeys) {
		MADModelQueryLink *link = [self.document.documentModel.firstQuery.links objectForKey:linkID];
		if (link) {
			[self layoutQueryLinkViewControllerWithModelObject:link];
		}
	}
	

}

- (void)didReceiveMemoryWarning {
	[super didReceiveMemoryWarning];
	[self archiveCache];
	[self clearScreen];
}

/*

- (void)layoutQueryTables {
	NSArray *childControllers = self.childViewControllers;
	for (UIViewController *childContoller in childControllers) {

		if ([childContoller isKindOfClass:[MADQueryTableViewController class]]) {

			MADHierarchicalChildViewDefination *tableDefination = [self.cacheManager.cacheData tableDefinationForObjectID:((MADHierarchicalChildController *)childContoller).identifier];
			if (tableDefination == nil) {
				tableDefination = [MADHierarchicalChildViewDefination newTableDefination];
				tableDefination.center = CGCenterRect(self.scrollView.bounds);
				[self.cacheManager.cacheData addTableDefination: tableDefination
									   forObjectID: ((MADHierarchicalChildController *)childContoller).identifier];
			}
			
			if (tableDefination.root) {
				[self.rootTables addObject: @(((MADHierarchicalChildController *)childContoller).identifier)];
			}

			childContoller.view.frame = CGRectMake(tableDefination.center.x - childContoller.view.frame.size.width / 2,
												   tableDefination.center.y - childContoller.view.frame.size.height / 2,
												   childContoller.view.frame.size.width,
												   childContoller.view.frame.size.height);
			childContoller.view.center = tableDefination.center;
		}
	}
}

- (void)layoutQueryLinks {
	NSEnumerator <MADModelQueryLink *> *queryLinkEnumerator = self.document.documentModel.firstQuery.links.objectEnumerator;
	for (MADModelQueryLink *link in queryLinkEnumerator) {
		[self layoutQueryLinkViewControllerWithModelObject:link];
	}
	[self.view setNeedsLayout];
}

*/

#pragma mark -
#pragma mark Store Context Observer

- (void)managedObjectContextWillSave:(NSNotification *)notification {
/*
	NSArray *insertedObjects = notification.userInfo[RptqStoreContextInsertedObjectsKey];
	NSArray *updatedObjects = notification.userInfo[RptqStoreContextUpdatedObjectsKey];
	NSArray *deletedObjects = notification.userInfo[RptqStoreContextDeletedObjectsKey];
*/
}

- (void)managedObjectContextDidSave:(NSNotification *)notification {
	/*
	NSArray *insertedObjects = notification.userInfo[RptqStoreContextInsertedObjectsKey];
	NSArray *updatedObjects = notification.userInfo[RptqStoreContextUpdatedObjectsKey];
	NSArray *deletedObjects = notification.userInfo[RptqStoreContextDeletedObjectsKey];
	
	RptqQuery *updatedQuery = nil;
	BOOL needsLayout = NO;
	
#pragma mark Handle inserted objects
	
	for (id insertedObject in insertedObjects) {
		
		if ([insertedObject isKindOfClass:[RptqQueryLinks class]]) {
			
			//User adding a link starting point...
			RptqQueryLinks *insertedQueryLinks = insertedObject;
			//[self insertQueryLink:insertedQueryLinks];
			
		} else if ([insertedObject isKindOfClass:[RptqQueryTable class]]) {
			
			//User adding a table starting point...
			RptqQueryTable *insertedQueryTable = insertedObject;
			//[self insertQueryTable:insertedQueryTable];
		}
	}
	
#pragma mark Handle updated objects

	CGFloat height;
	NSUInteger rootTableCount;

	if (updatedObjects.count) {

		NSMutableArray *updatedTables;
		updatedTables = [[NSMutableArray alloc] initWithCapacity:updatedObjects.count];

		for (const id updatedObject in updatedObjects) {
			
			if ([updatedObject isKindOfClass:[RptqQueryTable class]]) {
				[updatedTables addObject:updatedObject];
		
			} else if ([updatedObject isKindOfClass:[RptqQuery class]]) {
				updatedQuery = updatedObject;
			}
		}

		if (updatedQuery && updatedTables.count > 0) {
			
			MADHierarchicalChildController *updatedItem;
			
			NSNumber *updatedTableID = nil, *effectedLinkID = nil;
			for (RptqQueryTable *updatedTable in updatedTables) {
				if (![updatedTable.inQuery.objectID isEqual:updatedQuery.objectID]) {

					updatedTableID = @(updatedTable.identifier);
					//Table was remvoed from query... so remove it from screen.
					updatedItem = self.controllersByObjectID[updatedTableID];
					
					if (updatedItem != nil) {
						
						[self.rootTables removeObject:updatedTableID];
						[self.cacheManager.cacheData removeTableDefinationForObjectID:updatedTable.identifier];
						[self removeViewController:updatedItem];
						
						for (RptqQueryLinks *link in updatedQuery.hasQueryLinks) {
							if ([link isConnectedToTable:updatedTable]) {
								effectedLinkID = @(link.identifier);
								MADConnectorView *connectorView = self.connectionViewsByObjectID[effectedLinkID];
								[connectorView removeFromSuperview];
								
								[self.view setNeedsLayout];
							}
						}
						needsLayout = YES;
					}
				}
			}
		}
	}

#pragma mark Handle deleted objects

	if (deletedObjects.count > 0) {
		NSNumber *effectedLinkID = nil;
		for (RptqQueryLinks *link in deletedObjects) {
			effectedLinkID = @(link.identifier);
			MADConnectorView *connectorView = self.connectionViewsByObjectID[effectedLinkID];
			[connectorView removeFromSuperview];
			
			[self.view setNeedsLayout];
		}
		needsLayout = YES;
	}
	
#pragma mark Handle deleted objects
	
	//for (id deletedObject in deletedObjects) {
	//    if ([deletedObject isKindOfClass:[RptqQueryTable class]]) {
	//        [self deleteQueryTable:deletedObject];
	//        [self.view setNeedsLayout];
	//    }
	//}

	//[self.view layoutIfNeeded];
	 
	 */
}

#pragma mark -
#pragma mark MADViewControllerStandardProtocol

- (void)viewControllerDidFinish:(id)sender {
	[self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark -
#pragma mark Cache Operations

- (MADQueryVisualizationCacheManager *)cacheManager {
	if (_cacheManager == nil) {
		MADQueryVisualizationCacheManager *cacheManager = [[MADQueryVisualizationCacheManager alloc] initWithURL:self.localCacheFileURL];
		_cacheManager = cacheManager;
	}
	return _cacheManager;
}

- (void)updateCache {
	MADocument *doc = self.document;
	[self.cacheManager updateCacheWithQuery: doc.documentModel.firstQuery
							  contentOffset: self.scrollView.contentOffset
								  zoomScale: self.scrollView.zoomScale
									 center: ^CGPoint(NSNumber *tableID) {
		MADHierarchicalChildController *schemaController = self.controllersByObjectID[tableID];
		return schemaController.view.center;
	}];
}

- (BOOL)prepareVisualizationCacheDirectory {
	NSURL *fileURL = self.localCacheFileURL;
	if (fileURL == nil) return NO;
	NSError *error = nil;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:fileURL.URLByDeletingLastPathComponent
										 createIfMissing:YES
												   error:&error]) {
		os_log_error(GetDesignerLog(), "Visualization cache unavailable: %@", error);
		return NO;
	}
	return YES;
}

- (void)archiveCache {
	if (![self prepareVisualizationCacheDirectory]) return;
	[self updateCache];
	[self.cacheManager archiveCache];
}

- (NSString *)cacheFileName {
	return [MADQueryVisualizationViewController cacheFileNameForDocument:self.document];
}

- (NSURL *)localCacheFileURL {
	if (_localCacheFileURL == nil) {
		NSURL *url = [MADURLFactory newURLForLocalCacheDirectoryForGroupIdentifier:[AppDelegate groupIdentifier]];
		url = [url URLByAppendingPathComponent: [self cacheFileName] isDirectory: NO];
		_localCacheFileURL = url.copy;
	}
	return _localCacheFileURL;
}

+ (NSString *)cacheFileNameForDocument:(MADocument *)document {
	NSString *filename = document.fileURL.lastPathComponent.stringByDeletingPathExtension;
	return [MADHierarchicalDisplayModel cacheFileNameForFileName:filename];
}

#pragma mark -
#pragma mark Gesture recognizer actions

- (void)handlePanPiece:(UIPanGestureRecognizer *)gestureRecognizer {
	int64_t tableID = ((MADQueryVisualizationSchemaView *)gestureRecognizer.view).identifier;
	NSAssert(tableID > 0, @"We expect an ID");
	if (!tableID) return;
	
	[MADGestureRecognizerAnchorPoint adjustAnchorPointForGestureRecognizer:gestureRecognizer];
	UIWindow *window = self.view.window;
	CGPoint pointInView = [window convertPoint: [gestureRecognizer locationInView:window]
										toView: self.contentView];
	NSDictionary <NSString *, NSLayoutConstraint *> *constraints = [self.constraints objectForKey: @(tableID)];
	constraints[keyCenterX].constant = pointInView.x;
	constraints[keyCenterY].constant = pointInView.y;

	MADHierarchicalChildController *movingController = self.controllersByObjectID[@(tableID)];
	[self didMoveFieldRect: movingController animated: NO];
	
	if (gestureRecognizer.state == UIGestureRecognizerStateEnded) {
		
		if (self.cacheManager.cacheData) {
			MADHierarchicalChildViewDefination *tableDefination = [self.cacheManager.cacheData tableDefinationForObjectID:tableID];
			tableDefination.center = pointInView;
		}
		[self archiveCache];
		
	} else if (gestureRecognizer.state == UIGestureRecognizerStateBegan) {
 
		UIView *gestureView = gestureRecognizer.view;
		if (gestureView != nil) {
			[self.contentView bringSubviewToFront:gestureView];
			NSSet <NSNumber /*MADModelQueryLink*/ *> *queryLinks = [self.document.documentModel.firstQuery linksForQueryTable:tableID];
			NSEnumerator <MADConnectorView *> *views = self.connectionViewsByObjectID.objectEnumerator;
			for (MADConnectorView *view in views) {
				if ([queryLinks containsObject:view.key]) {
					[self.contentView bringSubviewToFront:view];
				}
			}
		}
	}
}

#pragma mark -
#pragma mark Change UI on IR Diagram

- (void)clearScreen {
	for (UIViewController *viewController in self.childViewControllers) {
		[self removeViewController:viewController];
	}
	for (UIView *subview in self.contentView.subviews) {
		[subview removeFromSuperview];
	}
}

- (void)redraw:(BOOL)animated {
	[self clearScreen];
	[self.rootTables removeAllObjects];
	[self.controllersByObjectID removeAllObjects];
	[self.connectionViewsByObjectID removeAllObjects];
	
	MADModelDocument *document = _document.documentModel;
	MADModelQuery *query = document.firstQuery;
	
	MADQueryVisualizationModel *queryVisualizationModel = [[MADQueryVisualizationModel alloc] initWithQuery:query];
	MTLinkedList *topologicallySortedTables = queryVisualizationModel.topologicallySortedTables;
	
	__weak MADQueryVisualizationViewController *wself = self;
	
	NSMutableArray <MADQueryTableViewController *> *viewControllers = [[NSMutableArray alloc] init];
	for (MTPair *pair in topologicallySortedTables) {

		MTVertex *vertexTableID = pair.former;

		if (vertexTableID.object != nil) {
			
			NSNumber *objectID = ((NSNumber *)vertexTableID.object).copy;
			int64_t tableID = objectID.longLongValue;
			
			BOOL topLevel = [queryVisualizationModel isTopLevel:objectID];
			if (topLevel) {
				[self.rootTables addObject: objectID];
			}
			MADQueryTableViewController *viewController = [MADQueryTableViewController newQueryTableViewController: tableID
																											  root: topLevel
																										  delegate: self
																										  document: self.document];
			viewController.view.translatesAutoresizingMaskIntoConstraints = NO;
			[viewControllers addObject:viewController];
		}
	}

	
	MADHierarchicalDisplayModel *cacheData = nil;
	NSString *path = self.localCacheFileURL.filePathURL.path.copy;
	if (path != nil && [self prepareVisualizationCacheDirectory] &&
		[[NSFileManager defaultManager] fileExistsAtPath:path]) {
		cacheData = [self.cacheManager loadCache];
	}
	
	if (cacheData != nil) {
		self.scrollView.contentOffset = cacheData.scrollViewContentOffset;
		self.scrollView.zoomScale = cacheData.scrollViewZoomScale;
	}
	
	void(^completion)(void) = ^() {
		MADQueryVisualizationViewController *sself = wself;
		if (!sself) return;
		MADModelDocument *modelDocument = sself.document.documentModel;
		MADModelQuery *modelQuery = modelDocument.firstQuery;
		NSEnumerator <MADModelQueryLink *> *queryLinks = modelQuery.links.objectEnumerator;
		
		for (MADModelQueryLink *link in queryLinks) {
			[sself addLinkViewControllerForQueryLinkModel:link animated:animated];
		}
		
		NSEnumerator <MADConnectorView *> *views = sself.connectionViewsByObjectID.objectEnumerator;
		for (UIView *view in views) {
			[sself.contentView bringSubviewToFront:view];
		}
	};
	
	[self addViewControllers: viewControllers
				   cacheData: cacheData
	 queryVisualizationModel: queryVisualizationModel
					animated: animated
				  completion: completion];
}

- (void)addViewControllers:(NSArray <MADQueryTableViewController *> *)viewControllers
				 cacheData:(MADHierarchicalDisplayModel *)cacheData
   queryVisualizationModel:(MADQueryVisualizationModel *)queryVisualizationModel
				  animated:(BOOL)animated
				completion:(void(^)(void))completion {
	
	bool hasCachedData = cacheData != nil;
	CGPoint startPoint = CGPointMake(100.0, 100.0);
	for (MADQueryTableViewController *viewController in viewControllers) {
		int64_t tableID = viewController.identifier;
		
		MADHierarchicalChildViewDefination *tableDef = cacheData != nil ? [cacheData tableDefinationForObjectID:tableID] : nil;
		
		
		
		CGPoint center;
		if (hasCachedData) {
			center = tableDef.center;
		} else {
			center = startPoint;
			startPoint.x = startPoint.x + 150.0;
			startPoint.y = startPoint.y + 100.0;
		}
		NSDictionary <NSString *, NSLayoutConstraint *> *constraints = [self constraints:viewController center:center];
		
		NSNumber *identifier = @(viewController.identifier);
		[self.constraints setObject:constraints forKey:identifier];
		viewController.root = [queryVisualizationModel isTopLevel:identifier];
		
		self.controllersByObjectID[identifier] = viewController;;
		
		UIPanGestureRecognizer *panGesture = [MADQueryVisualizationViewController newGestureRecognizerPanPiece:self];
		[self.scrollView.panGestureRecognizer requireGestureRecognizerToFail:panGesture];
		[viewController.view addGestureRecognizer:panGesture];
		[viewController willMoveToParentViewController:self];
		
		[self addChildViewController:viewController];
		
		[viewController beginAppearanceTransition:YES animated:YES];
		viewController.view.bounds = CGRectMake(0.0, 0.0, viewController.preferredContentSize.width, viewController.preferredContentSize.height);
		viewController.view.center = center;
		viewController.view.alpha = animated ? 0.0 : 1.0;
		[self.contentView addSubview: viewController.view];
		[self.contentView addConstraints: constraints.allValues];

		if (!animated) {
			[viewController endAppearanceTransition];
			[viewController didMoveToParentViewController:self];
		}
	}

	if (!animated) {
		if (completion != nil) {
			completion();
			return;
		} else {
			return;
		}
	}

	__weak MADQueryVisualizationViewController *weakself = self;
	[UIView animateWithDuration:0.5 animations: ^{
		for (MADQueryTableViewController *viewController in viewControllers) {
			[viewController.view setAlpha:1.0];
		}
	} completion:^(BOOL __unused finished) {
		__strong MADQueryVisualizationViewController *sself = weakself;
		if (sself) {
			for (MADQueryTableViewController *viewController in viewControllers) {
				[viewController endAppearanceTransition];
				[viewController didMoveToParentViewController:sself];
			}
		}
		if (completion) {
			completion();
		}
	}];

}

- (void)addViewController:(MADHierarchicalChildController *)viewController
				   center:(CGPoint)center
					 root:(BOOL)root
				 animated:(BOOL)animated
			   completion:(void(^)(void))completion {
	
	NSDictionary <NSString *, NSLayoutConstraint *> *constraints = [self constraints:viewController center:center];
	[self.constraints setObject:constraints forKey:@(viewController.identifier)];
	viewController.root = root;
	self.controllersByObjectID[@(viewController.identifier)] = viewController;;
	
	UIPanGestureRecognizer *panGesture = [MADQueryVisualizationViewController newGestureRecognizerPanPiece:self];
	[self.scrollView.panGestureRecognizer requireGestureRecognizerToFail:panGesture];
	
	[viewController.view addGestureRecognizer:panGesture];
	[viewController willMoveToParentViewController:self];
	[self addChildViewController:viewController];
	[viewController beginAppearanceTransition:YES animated:YES];
	
	viewController.view.center = center;
	viewController.view.alpha = animated ? 0.0 : 1.0;
	[self.contentView addSubview: viewController.view];
	[self.contentView addConstraints: constraints.allValues];
	
	if (animated) {
		[UIView animateWithDuration:0.5 animations: ^{
			[viewController.view setAlpha:1.0];
		} completion:^(BOOL __unused finished) {
			[viewController endAppearanceTransition];
			[viewController didMoveToParentViewController:self];
			completion();
		}];
	} else {
		[viewController endAppearanceTransition];
		[viewController didMoveToParentViewController:self];
		completion();
	}
}

- (void)addTableToDynamics:(MADHierarchicalChildController *)controller isRoot:(BOOL)isRoot {

}

#pragma mark Add Query Visualization Items

- (void)insertQueryTable:(NSNotification *)note {
	if (![note.name isEqualToString:MADNotificationQueryTableInsert]) return;

	NSEnumerator *insertedTables = note.userInfo.objectEnumerator;
	CGFloat contentViewHeight = self.contentView.bounds.size.height;
	for (MADModelQueryTable *insertedTable in insertedTables) {
		[self.rootTables addObject: insertedTable.objectID];
		
		MADQueryTableViewController *viewController = [MADQueryTableViewController newQueryTableViewController:insertedTable.identifier
																										  root:YES
																									  delegate:self
																									  document:self.document];
		viewController.view.translatesAutoresizingMaskIntoConstraints = NO;
		
		[self addViewController: viewController
						 center: MADPointInsertTable(contentViewHeight / 2.0, self.rootTables.count)
						   root: YES
					   animated: YES
					 completion: ^{ }];

	}
}

- (void)handleInsertQueryLink:(NSNotification *)note {
	if (![note.name isEqualToString:MADNotificationQueryLinkInsert]) return;
	NSEnumerator <MADModelQueryLink *> *insertedLinks = note.userInfo.objectEnumerator;
	for (MADModelQueryLink *insertedLink in insertedLinks) {
		
		NSNumber *leftFieldID = @(insertedLink.leftFieldIdentifier.tableID);
		MADHierarchicalChildController *leftTVC = self.controllersByObjectID[leftFieldID];
		
		NSNumber *rightFieldID = @(insertedLink.rightFieldIdentifier.tableID);
		MADHierarchicalChildController *rightTVC = self.controllersByObjectID[rightFieldID];
		
		[self.rootTables removeObject: leftFieldID];
		
		if ([leftTVC isEqual:rightTVC] == NO) {
			[self addLinkViewControllerForQueryLinkModel: insertedLink
												animated: YES];
		}
	}
}

#pragma mark Remove Query Visualization Items

- (void)deleteQueryTable:(NSNotification *)note {
	if (![note.name isEqualToString:MADNotificationQueryTableDelete]) return;
	
	MADModelQueryTable *deletedTable;
	
	NSEnumerator *deletedTables = note.userInfo.objectEnumerator;
	for (deletedTable in deletedTables) {
		MADHierarchicalChildController *viewController = self.controllersByObjectID[deletedTable.objectID];
		if (viewController) {
			[viewController willMoveToParentViewController:nil];
			[viewController.view removeFromSuperview];
			[viewController removeFromParentViewController];
			[viewController didMoveToParentViewController:nil];
			[self.controllersByObjectID removeObjectForKey:deletedTable.objectID];
			[self removeViewController:viewController];
			//[self.view setNeedsLayout];
		}
	}
	//[self.view layoutIfNeeded];
}

- (void)deleteQueryLink:(NSNotification *)note {
	if (![note.name isEqualToString:MADNotificationQueryLinkDelete]) return;
	MADModelQuery *query = note.object;
	NSEnumerator *deletedLinks = note.userInfo.objectEnumerator;
	for (MADModelQueryLink *deletedLink in deletedLinks) {
		NSSet <NSNumber *> *orphaned = [query orphanedQueryTables];

		for (NSNumber *orphanedTableIDs in orphaned) {
			@autoreleasepool {
				MADHierarchicalChildViewDefination *tableDefination = [self.cacheManager.cacheData tableDefinationForObjectID:orphanedTableIDs.longLongValue];
				tableDefination.root = YES;
				MADHierarchicalChildController *tableController = self.controllersByObjectID[@(orphanedTableIDs.longLongValue)];
				tableController.root = YES;
				[self.rootTables addObject: orphanedTableIDs];
			}
		}
		
		MADConnectorView *connectorView = self.connectionViewsByObjectID[deletedLink.objectID];
		[self.connectionViewsByObjectID removeObjectForKey:deletedLink.objectID];
		[connectorView removeFromSuperview];
	}
}

#pragma mark - Layout

- (void)didMoveFieldRect:(id)sender animated:(BOOL)animated {
	if ([sender isKindOfClass:[MADQueryTableViewController class]]) {
		MADQueryTableViewController *controller = (MADQueryTableViewController *)sender;
		NSEnumerator <MADModelQueryLink *> *links = self.document.documentModel.firstQuery.links.objectEnumerator;
		for (MADModelQueryLink *link in links) {
			if (link.leftFieldIdentifier.tableID == controller.identifier ||
				link.rightFieldIdentifier.tableID == controller.identifier) {
				[self layoutQueryLinkViewControllerWithModelObject: link];
			}
		}
	}
}

- (void)layoutQueryLinkViewControllerWithModelObject:(MADModelQueryLink *)link {
 
	MADConnectorView *connectorView = self.connectionViewsByObjectID[link.objectID];
	
	const CGFloat padding = 44.0;

	CGFloat(^bottomLeftY)(CGRect) = ^CGFloat(CGRect rect) {
		return rect.origin.y + rect.size.height;
	};
	
	void(^translatePoint)(CGPoint *, CGFloat, CGFloat) = ^void(CGPoint *p, CGFloat translateHorizontal, CGFloat translateVertical) {
		(*p).x += translateHorizontal;
		(*p).y += translateVertical;
	};
	
	void(^repositionRect)(CGRect *, CGRect *, CGFloat) = ^void(CGRect *rectParent, CGRect *rectChild, CGFloat rectParentBottomY) {
		if ((*rectParent).origin.y + (*rectParent).size.height > rectParentBottomY) {
			(*rectParent) = CGRectMake((*rectParent).origin.x, rectParentBottomY - (*rectParent).size.height, (*rectParent).size.width, (*rectParent).size.height);
		} else if ((*rectParent).origin.y < (*rectChild).origin.y) {
			(*rectParent) = CGRectMake((*rectParent).origin.x, (*rectChild).origin.y, (*rectParent).size.width, (*rectParent).size.height);
		}
	};
	
	CGRect(^mainFrame)(CGPoint, CGPoint, CGFloat, CGFloat, CGFloat) = ^ CGRect(CGPoint acl, CGPoint acr, CGFloat insete, CGFloat insets, CGFloat insetsY) {
		return CGRectMake(acl.x - insets - insete, acl.y - insets - insetsY,
						  acr.x - acl.x + (insets * 2.0) + (insete * 2.0),
						  acr.y - acl.y + (insets * 2.0) + insetsY * 2.0);
	};
	
	BOOL(^updateAnchorPoints)(CGPoint *, CGFloat, CGPoint *, CGFloat, CGFloat *extraInset) = ^ BOOL(CGPoint *leftPoint, CGFloat leftHeight, CGPoint *rightPoint, CGFloat rightHeight, CGFloat *extraInset) {
		
		BOOL topLeftToBottomRight;
		if ((*leftPoint).x < (*rightPoint).x) {
			*extraInset = 0.0;
			if ((*leftPoint).y < (*rightPoint).y) {
				topLeftToBottomRight = YES;
			} else {
				topLeftToBottomRight = NO;
				(*leftPoint).y += leftHeight;
				(*rightPoint).y -= rightHeight;
			}
		} else {
			*extraInset = -20.0;
			if ((*leftPoint).y < (*rightPoint).y) {
				topLeftToBottomRight = NO;
			} else {
				topLeftToBottomRight = YES;
				(*leftPoint).y += leftHeight;
				(*rightPoint).y -= rightHeight;
			}
		}
		return topLeftToBottomRight;
	};
	
	MADocument *document = self.document;
	MADModelDatabase *firstDatabase = document.documentModel.firstDatabase;
	MADModelQuery *firstQuery = firstDatabase.firstQuery;
	
	MADModelQueryTable *rightQueryTable = firstQuery.tables[link.rightTableObjectID];
	MADModelTable *rightTable = firstDatabase.tableDictionary[rightQueryTable.schemaTableID];
	MADModelQueryField *rightQueryField = rightQueryTable.queryFields[link.rightFieldObjectID];
	MADModelField *rightField = rightTable.fields[rightQueryField.schemaFieldID];
	MADHierarchicalChildController *rightTableViewController = self.controllersByObjectID[link.rightTableObjectID];
	CGRect rightCellFrameInTable = [rightTableViewController rectForFieldID: rightField.identifier
																	 inView: rightTableViewController.view];
	
	MADModelQueryTable *leftQueryTable = firstQuery.tables[link.leftTableObjectID];
	MADModelTable *leftTable = firstDatabase.tableDictionary[leftQueryTable.schemaTableID];
	MADModelQueryField *leftQueryField = leftQueryTable.queryFields[link.leftFieldObjectID];
	MADModelField *leftField = leftTable.fields[leftQueryField.schemaFieldID];
	MADHierarchicalChildController *leftTableViewController = self.controllersByObjectID[link.leftTableObjectID];
	CGRect leftCellFrameInTable = [leftTableViewController rectForFieldID: leftField.identifier
																   inView: leftTableViewController.view];

	CGFloat leftTableBottomY = bottomLeftY(leftTableViewController.frame);
	
	CGRect leftTableViewControllerFrame = leftTableViewController.frame;
	repositionRect(&leftCellFrameInTable, &(leftTableViewControllerFrame), leftTableBottomY);
	
	CGRect convertedRect = [self.contentView convertRect: leftCellFrameInTable fromView: leftTableViewController.view];
	CGPoint leftCellAnchorPoint = CGCenterOfRect(convertedRect);
	translatePoint(&leftCellAnchorPoint, padding, 0.0);

	CGFloat rightTableBottomY = bottomLeftY(rightTableViewController.frame);
	CGRect rightTableViewControllerFrame = rightTableViewController.frame;
	repositionRect(&rightCellFrameInTable, &(rightTableViewControllerFrame), rightTableBottomY);
	
	convertedRect = [self.contentView convertRect: rightCellFrameInTable
										 fromView: rightTableViewController.view];
	CGPoint rightCellAnchorPoint = CGCenterOfRect(convertedRect);
	translatePoint(&rightCellAnchorPoint, -padding, 0.0);
	CGFloat extraInset = 0.0;
	connectorView.leftViewIsInital = directionHorizontal(leftCellAnchorPoint, rightCellAnchorPoint) == MADDirectionLeft;
	connectorView.topLeftToBottomRight = updateAnchorPoints(&leftCellAnchorPoint, leftCellFrameInTable.size.height, &rightCellAnchorPoint, rightCellFrameInTable.size.height, &extraInset);
	connectorView.frame = mainFrame(leftCellAnchorPoint, rightCellAnchorPoint, extraInset, 0.0, 10.0);
	[connectorView setNeedsDisplay];
}

#pragma mark -
#pragma mark View Controller Container

- (void)removeViewController:(UIViewController *)viewController {
		[viewController willMoveToParentViewController:nil];
		[viewController.view removeFromSuperview];
		[viewController removeFromParentViewController];
		[viewController didMoveToParentViewController:nil];
		[self.view setNeedsLayout];
		[self.view layoutIfNeeded];
}

- (NSDictionary <NSString *, NSLayoutConstraint *> *)constraints:(MADHierarchicalChildController *)vc center:(CGPoint)c {
	NSLayoutConstraint *width = [MADLayoutConstraint LayoutConstraint: vc.view width: vc.preferredContentSize.width];
	NSLayoutConstraint *height = [MADLayoutConstraint LayoutConstraint: vc.view height: vc.preferredContentSize.height];
	NSLayoutConstraint *centerX = [MADLayoutConstraint LayoutConstraint: vc.view toView: self.contentView centerX: c.x];
	NSLayoutConstraint *centerY = [MADLayoutConstraint LayoutConstraint: vc.view toView: self.contentView centerY: c.y];
	return @{
		keyCenterX: centerX,
		keyCenterY: centerY,
		keyWidth: width,
		keyHeight: height,
	};
}

+ (UIPanGestureRecognizer *)newGestureRecognizerPanPiece:(id <UIGestureRecognizerDelegate>)delegate {
	UIPanGestureRecognizer *panGesture = [[UIPanGestureRecognizer alloc] initWithTarget: delegate
																				 action: @selector(handlePanPiece:)];
	panGesture.delegate = delegate;
	return panGesture;
}

#pragma mark -
#pragma mark Adding Child View Controllers

- (void)addLinkViewControllerForQueryLinkModel:(MADModelQueryLink *)link animated:(BOOL)animated {
	MADConnectorView *connectorView = [[MADConnectorView alloc] initWithFrame:CGRectZero];
	connectorView.userInteractionEnabled = NO;
	connectorView.identifier = link.identifier;
	connectorView.autoresizesSubviews = NO;
	connectorView.translatesAutoresizingMaskIntoConstraints = NO;

	CGRect desiredFrame = connectorView.frame;
	CGPoint desiredCenter = connectorView.center;
	CGAffineTransform desiredTransform = connectorView.transform;
	
	connectorView.bounds = CGRectZero;
	connectorView.center = desiredCenter;
	if (animated) {
		connectorView.transform = animated ? CGAffineTransformIdentity : MADAffineTransformSwing();
	}
	
	self.connectionViewsByObjectID[link.objectID] = connectorView;
	
	if (!animated) {
		[self layoutQueryLinkViewControllerWithModelObject:link];
	}
	
	[self.contentView addSubview:connectorView];
	
	MTBlockResultVoid animateFrameTransform = ^() {
		connectorView.frame = desiredFrame;
		connectorView.transform = desiredTransform;
	};
	
	if (animated) {
		[UIView animateWithDuration: 0.3 delay: 0.0
							options: UIViewAnimationOptionCurveEaseInOut
						 animations: animateFrameTransform
						 completion: nil];
		[self layoutQueryLinkViewControllerWithModelObject:link];
	}
}

@end
