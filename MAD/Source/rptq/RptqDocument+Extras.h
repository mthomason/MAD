//
//  NSObject+RptqDocument_Extras.h
//  Reports
//
//  Created by Michael Thomason on 2/12/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_RptqDocument_Extras_h
#define Reports_RptqDocument_Extras_h

#import <MAD/RptqDocument.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/MADReportSectionRepresentation.h>
#import <MAD/MTPaper.h>

@class MADDatabase, MADErrorContainer, RptqDocumentElement, RptqQuery,
	   RptqQueryPredicate, RptqQueryLinks, RptqQueryField, RptqQueryTable;

NS_ASSUME_NONNULL_BEGIN

@interface RptqDocument (Extras)

	/// The document's first database, or nil when it has none.
	@property (readonly, nullable) RptqDatabase *defaultDatabase;

	/// The report's own source query, or nil when it has none.  A composed
	/// document's root is excluded.
	@property (readonly, nullable) RptqQuery *mainQuery;

	+ (instancetype)newDocumentForManagedObjectContext:(RptqStoreContext *)objectContext;
	/// The context's last document, or nil when it holds none.
	+ (nullable instancetype)newDocumentReadFromManagedObjectContext:(RptqStoreContext *)objectContext;

	/// nil for a type or level the document does not carry.
	- (nullable RptqDocumentSection *)documentSectionForType:(MADDocumentSectionType)type
													andLevel:(NSUInteger)level;
	/// nil for a row the document does not carry.
	- (nullable RptqDocumentSection *)documentSectionForSelectedIndex:(NSUInteger)selectedIndex
													withNumberOfGroups:(NSUInteger)numberOfGroups;
										  
	- (void)storeDatabaseConnectionDefination:(MADDatabase *)database
					  forManagedObjectContext:(RptqStoreContext *)managedObjectContext;
	- (MADErrorContainer *)storeTablesAndFieldsForTables:(NSArray *)tables
										   fieldsByTable:(NSDictionary *)fieldsByTable
								 andManagedObjectContext:(RptqStoreContext *)managedObjectContext;
	
	- (void)setNewPageAfter:(BOOL)newPageAfter forSectionAtRow:(NSUInteger)sectionRow;
	- (void)setNumberOfRows:(int32_t)numberOfRows forSectionAtRow:(NSUInteger)sectionRow;
	- (void)setHeight:(double)height forSectionAtRow:(NSUInteger)sectionRow;
	- (void)setVisibility:(BOOL)isVisible forSectionAtRow:(NSUInteger)sectionRow;

	- (void)addQueryLink:(RptqQueryLinks *)queryLink;
	- (void)addPredicate:(RptqQueryPredicate *)predicate;
	/// nil when the definition's type is unknown, or when an image element is
	/// skipped on a platform without UIKit; nothing is inserted in that case.
	- (nullable RptqDocumentElement *)addDocumentObject:(NSDictionary *)defination
								 managedObjectContext:(RptqStoreContext *)managedObjectContext;
	- (BOOL)newPageAfterSectionAtRow:(NSUInteger)sectionRow;

	- (MTPaperType)paperType;

	/// Validates a composition graph: every upstream reference resolves, and the
	/// dependency graph has no cycle.  An error names the affected query.  A
	/// document with no root is not composed and trivially validates.
	- (BOOL)validateCompositionGraphWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

	/// The root's projected query fields, ordered by their output index.  Each
	/// field carries its root output key and its source query and schema field.
	/// Nil with `error` when a composed document records no output order (an
	/// earlier store or an unset projection) -- never an invented order.
	- (nullable NSArray<RptqQueryField *> *)orderedCompositionOutputsWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

	/// Converts an ordinary single-query report into a one-child composition: the
	/// report's query and connection become the child, a new root projects the
	/// child's fields with derived output keys, the child's groups and sort move to
	/// the root, and the layout's data-field, aggregate, and barcode field references
	/// rebind to the root's outputs so the existing bands and labels keep their
	/// values. Returns the new root, or nil with `error` (the report is left
	/// unchanged). The caller saves.
	- (nullable RptqQuery *)convertToCompositionWithChildName:(nullable NSString *)childName
														 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

	/// Adds a child query as a new input of the composed root: one upstream table
	/// with a root query field per child field, then derives output keys for those
	/// fields (preserving the root's existing outputs) and appends them to the root's
	/// output order. Returns the new root table, or nil with `error`. A nil `child`
	/// is reported through `error`. The caller saves.
	- (nullable RptqQueryTable *)addChildQuery:(nullable RptqQuery *)child
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
