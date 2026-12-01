//
//  MADQueryViewSectionDelegate.m
//  MAD Designer
//
//  Created by Michael Thomason on 6/24/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADQueryViewSectionDelegate.h"
#import <CoreGraphics/CGBase.h>
#import "MADTableViewCellQueryTableName.h"
#import "MADTableViewCellQueryLink.h"
#import "MADQueryViewControllerLayoutSectionSelectorProtocol.h"

@interface MADQueryViewSectionDelegate ()
	@property (nonatomic, assign, readwrite) MADIdentifierQueryViewSections querySection;
@end

@implementation MADQueryViewSectionDelegate

- (void)dealloc { }

- (instancetype)initWithNumberOfTables:(NSUInteger)numberOfTables position:(short)position {
	if (self = [super init]) {
	
		switch (numberOfTables) {
			case 0:
				
				switch (position) {
					case 0:
						_querySection = MADIdentifierQueryViewSectionsDatasource;
						break;
					case 1:
						_querySection = MADIdentifierQueryViewSectionsTables;
						break;
					case 2:
						_querySection = MADIdentifierQueryViewSectionsNumberOfQueryResults;
						break;
					default:
						break;
				}
				
				break;

			case 1:
				
				switch (position) {
					case 0:
						_querySection = MADIdentifierQueryViewSectionsDatasource;
						break;
					case 1:
						_querySection = MADIdentifierQueryViewSectionsTables;
						break;
					case 2:
						_querySection = MADIdentifierQueryViewSectionsGroups;
						break;
					case 3:
						_querySection = MADIdentifierQueryViewSectionsPredicate;
						break;
					case 4:
						_querySection = MADIdentifierQueryViewSectionsNumberOfQueryResults;
						break;
					default:
						break;
				}
				
				break;

			default:
				
				switch (position) {
					case 0:
						_querySection = MADIdentifierQueryViewSectionsDatasource;
						break;
					case 1:
						_querySection = MADIdentifierQueryViewSectionsTables;
						break;
					case 2:
						_querySection = MADIdentifierQueryViewSectionsLinks;
						break;
					case 3:
						_querySection = MADIdentifierQueryViewSectionsGroups;
						break;
					case 4:
						_querySection = MADIdentifierQueryViewSectionsPredicate;
						break;
					case 5:
						_querySection = MADIdentifierQueryViewSectionsNumberOfQueryResults;
						break;
					default:
						break;
				}

		}
	
	}
	return self;
}

- (NSInteger)numberOfRows {
	return [MADQueryViewSectionDelegate numberOfRowsForSection:_querySection];
}

- (NSString *)name {
	return [MADQueryViewSectionDelegate nameForSection:_querySection];
}

- (CGFloat)height {
	return [MADQueryViewSectionDelegate heightForSection:_querySection];
}

- (SEL)selector {
	return [MADQueryViewSectionDelegate selectorForSection:_querySection];
}

+ (NSInteger)numberOfRowsForSection:(MADIdentifierQueryViewSections)section {
	switch (section) {
			
		case MADIdentifierQueryViewSectionsDatasource:
		case MADIdentifierQueryViewSectionsSql:
		case MADIdentifierQueryViewSectionsNumberOfQueryResults:
			return 1;
			break;
		case MADIdentifierQueryViewSectionsDocumentGroups:
		case MADIdentifierQueryViewSectionsTables:
		case MADIdentifierQueryViewSectionsLinks:
		case MADIdentifierQueryViewSectionsGroups:
		case MADIdentifierQueryViewSectionsPredicate:
		default:
			return NSNotFound;
			break;
	}
}

+ (NSString *)nameForSection:(MADIdentifierQueryViewSections)section {
	switch (section) {
		case MADIdentifierQueryViewSectionsDocumentGroups:
		case MADIdentifierQueryViewSectionsGroups:
			return NSLocalizedString(@"Grouped By", @"Grouped By");
			break;
		case MADIdentifierQueryViewSectionsSql:
		case MADIdentifierQueryViewSectionsDatasource:
			return NSLocalizedString(@"Database Information", @"Database Information");
			break;
		case MADIdentifierQueryViewSectionsTables:
			return NSLocalizedString(@"Tables", @"Tables");
			break;
		case MADIdentifierQueryViewSectionsLinks:
			return NSLocalizedString(@"Joins", @"Joins");
			break;
		case MADIdentifierQueryViewSectionsPredicate:
			return NSLocalizedString(@"Having Specified Criteria", @"Having Specified Criteria");
			break;
		case MADIdentifierQueryViewSectionsNumberOfQueryResults:
			return NSLocalizedString(@"Limit Query Result", @"Limit Query Result");
			break;
		default:
			return nil;
			break;
	}
}

+ (CGFloat)heightForSection:(MADIdentifierQueryViewSections)section {
	switch (section) {
			
		case MADIdentifierQueryViewSectionsTables:
			return [MADTableViewCellQueryTableName defaultHeight];
			break;
			
		case MADIdentifierQueryViewSectionsLinks:
			return [MADTableViewCellQueryLink defaultHeight];
			break;
			
		case MADIdentifierQueryViewSectionsDocumentGroups:
		case MADIdentifierQueryViewSectionsDatasource:
		case MADIdentifierQueryViewSectionsGroups:
		case MADIdentifierQueryViewSectionsNumberOfQueryResults:
		case MADIdentifierQueryViewSectionsPredicate:
		case MADIdentifierQueryViewSectionsSql:
		default:
			return 44.0;
			break;
	}
}

+ (SEL)selectorForSection:(MADIdentifierQueryViewSections)section {
	switch (section) {
		case MADIdentifierQueryViewSectionsTables:
			return @selector(addTable:);
			break;
		case MADIdentifierQueryViewSectionsLinks:
			return @selector(addLink:);
			break;
		case MADIdentifierQueryViewSectionsGroups:
			return @selector(addGroup:);
			break;
		case MADIdentifierQueryViewSectionsPredicate:
			return @selector(addPredicate:);
			break;
		default:
			return nil;
			break;
	}
}

@end
