//
//  MADMacViewerViewController.m
//  MAD Designer (macOS)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADMacViewerViewController.h"
#import "MADMacDocument.h"
#import "MADMacWindowController.h"
#import "MADMacConnectionWindowController.h"
#import "MADMacTipBar.h"
#import "MADMacVerifiedExport.h"

#import <MAD/MAD.h>
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <Quartz/Quartz.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <math.h>

static const CGFloat kViewerTopToolbarHeight = 44.0;
static const CGFloat kViewerBottomStatusBarHeight = 34.0;
static const CGFloat kViewerTipBarHeight = 30.0;

static NSString * const MADMacViewerErrorDomain = @"com.everydayapps.mad.viewer";
typedef NS_ENUM(NSInteger, MADMacViewerErrorCode) {
	MADMacViewerErrorNoDocument = 1,
	MADMacViewerErrorUnknownFormat = 2,
	MADMacViewerErrorNodeUnsupported = 3,
	MADMacViewerErrorDocumentChanged = 4,
	MADMacViewerErrorPaperChanged = 5,
	MADMacViewerErrorNoDestination = 6,
	MADMacViewerErrorExportFailed = 7,
};

static NSError *MADViewerError(NSInteger code, NSString *reason, NSString *message) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message ?: NSLocalizedString(@"The report could not be exported.", @"Fallback error when an exporter reports failure without an error object.");
	if (reason.length > 0) info[MADMacReviewedExportReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADMacViewerErrorDomain code:code userInfo:info];
}

/// An SF Symbol image, or an invisible placeholder so the control keeps its geometry if
/// the symbol is unavailable.
static NSImage *MADViewerSymbolImage(NSString *name, NSString * _Nullable description) {
	NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:description];
	return image ?: [[NSImage alloc] initWithSize:NSMakeSize(14.0, 14.0)];
}

#pragma mark - Localized Formatting Helpers

static NSLocale *MADViewerEffectiveLocale(NSLocale * _Nullable locale) {
	return locale ?: [NSLocale currentLocale];
}

static NSString *MADViewerLanguageCodeForLocale(NSLocale *locale) {
	NSString *language = locale.languageCode.lowercaseString;
	if (language.length == 0) {
		NSString *identifier = locale.localeIdentifier.lowercaseString;
		if ([identifier hasPrefix:@"zh"]) language = @"zh";
		else if ([identifier hasPrefix:@"pt"]) language = @"pt";
		else language = identifier;
	}
	if ([language isEqualToString:@"pt"]) return @"pt-BR";
	if ([language isEqualToString:@"zh"]) return @"zh-Hans";
	return language ?: @"en";
}

/// Resolves a localized string for an explicit locale/bundle pair.  With both nil the
/// already-localized default (from NSLocalizedString) is returned unchanged.
static NSString *MADViewerLocalizedString(NSString *key,
										  NSString *defaultValue,
										  NSLocale * _Nullable locale,
										  NSBundle * _Nullable resourceBundle) {
	if (locale == nil && resourceBundle == nil) return defaultValue;
	NSBundle *base = resourceBundle ?: [NSBundle mainBundle];
	NSString *language = MADViewerLanguageCodeForLocale(MADViewerEffectiveLocale(locale));
	NSString *resources = base.resourcePath;
	if (resources.length > 0 && language.length > 0) {
		NSString *lproj = [resources stringByAppendingPathComponent:[language stringByAppendingPathExtension:@"lproj"]];
		if ([[NSFileManager defaultManager] fileExistsAtPath:lproj]) {
			NSBundle *languageBundle = [NSBundle bundleWithPath:lproj];
			if (languageBundle != nil) {
				NSString *value = [languageBundle localizedStringForKey:key value:nil table:nil];
				if (value.length > 0) return value;
			}
		}
	}
	NSString *fallback = [base localizedStringForKey:key value:nil table:nil];
	return fallback.length > 0 ? fallback : defaultValue;
}

static NSString *MADViewerGroupedNumber(unsigned long long value, NSLocale * _Nullable locale) {
	NSNumberFormatter *formatter = [[NSNumberFormatter alloc] init];
	formatter.numberStyle = NSNumberFormatterDecimalStyle;
	formatter.locale = MADViewerEffectiveLocale(locale);
	formatter.usesGroupingSeparator = YES;
	formatter.minimumFractionDigits = 0;
	formatter.maximumFractionDigits = 0;
	NSString *text = [formatter stringFromNumber:@(value)];
	return text.length > 0 ? text : [NSString stringWithFormat:@"%llu", value];
}

static NSString *MADViewerFormattedRefreshDate(NSDate * _Nullable date,
											   NSLocale * _Nullable locale,
											   NSTimeZone * _Nullable timeZone) {
	if (date == nil) return @"";
	NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
	formatter.locale = MADViewerEffectiveLocale(locale);
	formatter.dateStyle = NSDateFormatterMediumStyle;
	formatter.timeStyle = NSDateFormatterShortStyle;
	if (timeZone != nil) formatter.timeZone = timeZone;
	return [formatter stringFromDate:date] ?: @"";
}

static NSString *MADViewerFormattedDuration(NSTimeInterval seconds, NSLocale * _Nullable locale) {
	if (!isfinite(seconds) || seconds < 0.0) seconds = 0.0;
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	NSMeasurement *measurement = [[NSMeasurement alloc] initWithDoubleValue:seconds
																	   unit:[NSUnitDuration seconds]];
	NSMeasurementFormatter *formatter = [[NSMeasurementFormatter alloc] init];
	formatter.locale = effective;
	formatter.unitOptions = NSMeasurementFormatterUnitOptionsProvidedUnit;
	formatter.unitStyle = NSFormattingUnitStyleShort;
	NSNumberFormatter *numberFormatter = [[NSNumberFormatter alloc] init];
	numberFormatter.locale = effective;
	numberFormatter.minimumFractionDigits = 0;
	numberFormatter.maximumFractionDigits = (seconds > 0.0 && seconds < 0.001) ? 6 : 3;
	formatter.numberFormatter = numberFormatter;
	return [formatter stringFromMeasurement:measurement] ?: @"";
}

static BOOL MADViewerIsCancellationError(NSError * _Nullable error) {
	return error != nil &&
		[error.domain isEqualToString:MADOperationRefreshErrorDomain] &&
		error.code == MADOperationRefreshErrorCancelled;
}

static NSString *MADViewerErrorMessage(NSError * _Nullable error, NSString *fallback) {
	if (error == nil) return fallback;
	NSString *desc = error.localizedDescription ?: fallback;
	NSString *reason = error.localizedFailureReason;
	if (reason.length > 0 && ![reason isEqualToString:desc] && ![desc containsString:reason]) {
		return [NSString stringWithFormat:@"%@ — %@", desc, reason];
	}
	return desc;
}

#pragma mark - Refresh Details Model

@interface MADMacRefreshDetailRow : NSObject
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *value;
@property (nonatomic, copy, nullable) NSString *note;
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;
@end

@implementation MADMacRefreshDetailRow
- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
	return @{
		@"id": self.identifier ?: @"",
		@"label": self.label ?: @"",
		@"value": self.value ?: @"",
		@"note": self.note ?: (id)[NSNull null],
	};
}
@end

@interface MADMacRefreshDetails : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *unavailableMessage;
@property (nonatomic, copy) NSArray<MADMacRefreshDetailRow *> *rows;
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;
@end

@implementation MADMacRefreshDetails
- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
	NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray arrayWithCapacity:self.rows.count];
	for (MADMacRefreshDetailRow *row in self.rows) {
		[rows addObject:[row dictionaryRepresentation]];
	}
	return @{
		@"title": self.title ?: @"",
		@"unavailableMessage": self.unavailableMessage ?: (id)[NSNull null],
		@"rows": rows,
	};
}
@end

@interface MADMacRefreshDetailsViewController : NSViewController
@property (nonatomic, strong, readonly) MADMacRefreshDetails *details;
- (instancetype)initWithDetails:(MADMacRefreshDetails *)details;
@end

@interface MADMacDocument (MADMacViewerReviewedExport)
- (BOOL)isReviewedResult:(nullable MADDataResult *)reviewedResult
		  currentForQuery:(nullable RptqQuery *)query
					error:(NSError * _Nullable __autoreleasing *)error;
@end

@interface MADMacViewerViewController () <NSTableViewDataSource, NSTableViewDelegate>

@property (nonatomic, strong, readwrite) NSButton *refreshButton;
@property (nonatomic, strong, readwrite) NSButton *connectionButton;
@property (nonatomic, strong, readwrite) NSButton *exportButton;
@property (nonatomic, strong, readwrite) NSButton *printButton;
@property (nonatomic, strong, readwrite) NSPopUpButton *pageSizePopup;
@property (nonatomic, strong, readwrite) NSPopUpButton *exportFormatPopup;
@property (nonatomic, strong, readwrite) PDFView *pdfView;
@property (nonatomic, strong, readwrite) NSView *statusBarView;
@property (nonatomic, strong, readwrite) NSTextField *statusLabel;
@property (nonatomic, strong, readwrite, nullable) NSError *lastRefreshError;

@property (nonatomic, strong, readwrite) NSTableView *rowGridView;
@property (nonatomic, strong) NSScrollView *rowGridScrollView;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *gridRows;

@property (nonatomic, strong) NSProgressIndicator *spinner;
@property (nonatomic, strong) NSTextField *paperStatusLabel;
@property (nonatomic, strong) NSButton *zoomOutButton;
@property (nonatomic, strong) NSButton *zoomLabelButton;
@property (nonatomic, strong) NSButton *zoomInButton;
@property (nonatomic, strong) NSButton *prevPageButton;
@property (nonatomic, strong) NSTextField *pageNumberLabel;
@property (nonatomic, strong) NSButton *nextPageButton;
@property (nonatomic, strong) NSButton *overflowButton;
@property (nonatomic, strong) NSStackView *pageControlsStack;
@property (nonatomic, strong) MADMacTipBar *tipBar;

@property (nonatomic, assign, readwrite) MTPaperType renderedPaperType;
@property (nonatomic, assign, readwrite) CGSize renderedPaperSize;
@property (nonatomic, weak, nullable) NSSavePanel *activeExportSavePanel;
@property (nonatomic, strong, nullable) MADReportExportCancellation *activeVerifiedExportCancellation;
@property (nonatomic, copy) NSArray<Class<MADReportExporting>> *exporterClasses;

@property (nonatomic, strong, nullable) NSBundle *localizationBundle;
@property (nonatomic, strong, nullable) NSLocale *localizationLocale;
@property (nonatomic, assign) NSUInteger refreshGeneration;
@property (nonatomic, assign) NSUInteger activeRefreshGeneration;
@property (nonatomic, assign) NSUInteger activeDocumentRefreshGeneration;
@property (nonatomic, assign) NSUInteger lastDocumentRefreshGeneration;

@property (nonatomic, strong, nullable) MADDataResult *displayedResult;
@property (nonatomic, copy, nullable) NSString *displayedNodeName;
@property (nonatomic, strong, nullable) MADRefreshTelemetry *displayedTelemetry;
@property (nonatomic, assign) NSUInteger displayedReportRows;
@property (nonatomic, assign) NSUInteger displayedPageCount;
@property (nonatomic, assign) BOOL displayedPagesKnown;
@property (nonatomic, assign) BOOL displayedUsesRowGrid;
@property (nonatomic, strong, nullable) NSWindow *activeRefreshDetailsWindow;
@property (nonatomic, strong, nullable) NSView *emptyStateView;
@property (nonatomic, strong, nullable) NSTextField *emptyStateTitleLabel;
@property (nonatomic, strong, nullable) NSTextField *emptyStateMessageLabel;
@property (nonatomic, strong, nullable) NSButton *emptyStateRefreshButton;
@property (nonatomic, copy, nullable) NSString *emptyStateStateIdentifier;

- (void)setStatusMessage:(NSString *)message color:(NSColor *)color;
- (void)setStatusMessage:(NSString *)message color:(NSColor *)color detail:(nullable NSString *)detail;
- (void)invalidateRefreshStateForDocumentChange;
- (void)registerDocumentObserversForDocument:(nullable MADMacDocument *)document;
- (void)unregisterDocumentObserversForDocument:(nullable MADMacDocument *)document;
- (NSMenu *)buildOverflowMenu;
- (void)performRefreshWithCompletion:(nullable void (^)(BOOL success, NSError * _Nullable error))completion
				  presentAlerts:(BOOL)presentAlerts
				onRetrySuccess:(nullable void (^)(void))onRetrySuccess;
- (void)showRefreshFailureStatusForError:(nullable NSError *)error;
- (void)presentRefreshFailureAlertWithError:(nullable NSError *)error
							 onRetrySuccess:(nullable void (^)(void))onRetrySuccess;
- (BOOL)currentSelectionHasResult;
- (nullable MADDataResult *)currentSelectionResult;
- (nullable MADRefreshTelemetry *)telemetryForResult:(nullable MADDataResult *)result;
- (MADMacRefreshDetails *)currentRefreshDetails;
- (NSDictionary<NSString *, id> *)currentRefreshDetailsDictionary;
- (nullable NSViewController *)makeRefreshDetailsController;

+ (NSString *)statusMessageForPageCount:(NSUInteger)pageCount
							   rowCount:(NSUInteger)rowCount
						 isFreshRefresh:(BOOL)isFreshRefresh
							refreshDate:(nullable NSDate *)refreshDate
								 locale:(nullable NSLocale *)locale
								 bundle:(nullable NSBundle *)bundle;
+ (NSString *)gridStatusMessageForRowCount:(NSUInteger)rowCount
							isFreshRefresh:(BOOL)isFreshRefresh
							  refreshDate:(nullable NSDate *)refreshDate
								   locale:(nullable NSLocale *)locale
								   bundle:(nullable NSBundle *)bundle;
+ (NSString *)failureStatusMessageForError:(nullable NSError *)error
						 hasPreviousResult:(BOOL)hasPreviousResult
					   previousRefreshDate:(nullable NSDate *)previousRefreshDate
									locale:(nullable NSLocale *)locale
									bundle:(nullable NSBundle *)bundle;
+ (NSString *)cancellationStatusMessageWithPreviousResult:(BOOL)hasPreviousResult
									  previousRefreshDate:(nullable NSDate *)previousRefreshDate
												   locale:(nullable NSLocale *)locale
												   bundle:(nullable NSBundle *)bundle;
+ (MADMacRefreshDetails *)refreshDetailsForResult:(nullable MADDataResult *)result
										telemetry:(nullable MADRefreshTelemetry *)telemetry
										 nodeName:(NSString *)nodeName
										pageCount:(NSUInteger)pageCount
									   pagesKnown:(BOOL)pagesKnown
										  rowGrid:(BOOL)rowGrid
										   locale:(nullable NSLocale *)locale
										   bundle:(nullable NSBundle *)bundle
										 timeZone:(nullable NSTimeZone *)timeZone;
+ (NSDictionary<NSString *, id> *)refreshDetailsDictionaryForResult:(nullable MADDataResult *)result
														   telemetry:(nullable MADRefreshTelemetry *)telemetry
															nodeName:(NSString *)nodeName
														   pageCount:(NSUInteger)pageCount
														  pagesKnown:(BOOL)pagesKnown
															 rowGrid:(BOOL)rowGrid
															  locale:(nullable NSLocale *)locale
															  bundle:(nullable NSBundle *)bundle
															timeZone:(nullable NSTimeZone *)timeZone;

- (BOOL)finishReviewedExportForDocument:(nullable MADMacDocument *)reviewedDocument
                       headlessDocument:(nullable MADHeadlessDocument *)reviewedHeadlessDocument
                                  query:(nullable RptqQuery *)reviewedQuery
                         reviewedResult:(nullable MADDataResult *)reviewedResult
                              paperType:(MTPaperType)reviewedPaperType
                                 format:(nullable NSString *)formatName
                                  toURL:(nullable NSURL *)url
                               accepted:(BOOL)accepted
                                  error:(NSError * _Nullable __autoreleasing *)error;
- (nullable MADMacReviewedExport *)captureReviewedExportWithError:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSError *)reviewedExportRefusalForReview:(nullable MADMacReviewedExport *)review
                                              format:(nullable NSString *)formatName
                                               toURL:(nullable NSURL *)url;
- (BOOL)finishReviewedExportForReview:(nullable MADMacReviewedExport *)review
                               format:(nullable NSString *)formatName
                                toURL:(nullable NSURL *)url
                             accepted:(BOOL)accepted
                                error:(NSError * _Nullable __autoreleasing *)error;
- (void)performReviewedExportForReview:(nullable MADMacReviewedExport *)review
                                format:(nullable NSString *)formatName
                                 toURL:(nullable NSURL *)url
                            completion:(void (^)(BOOL exported, NSError * _Nullable error))completion;
- (BOOL)exportOrdinaryQuery:(nullable RptqQuery *)query
                     format:(NSString *)formatName
                      toURL:(NSURL *)url
                      error:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSError *)exportReadinessErrorWithResult:(nullable MADDataResult *)result;
- (void)presentExportRefusalWithError:(NSError *)error;
- (void)updateExportButtonAvailability;
- (BOOL)hasPrintablePages;
- (void)presentPrintRefusalWithMessage:(NSString *)message;
- (void)showEmptyStateWithIdentifier:(NSString *)identifier
							   title:(NSString *)title
							 message:(NSString *)message
						allowsRefresh:(BOOL)allowsRefresh;
- (void)hideEmptyState;

+ (NSString *)verificationFailureStatusMessageForPageCount:(NSUInteger)pageCount
												   rowCount:(NSUInteger)rowCount
												refreshDate:(nullable NSDate *)refreshDate
													 locale:(nullable NSLocale *)locale
													 bundle:(nullable NSBundle *)bundle;
+ (NSString *)gridVerificationFailureStatusMessageForRowCount:(NSUInteger)rowCount
												  refreshDate:(nullable NSDate *)refreshDate
													   locale:(nullable NSLocale *)locale
													   bundle:(nullable NSBundle *)bundle;

@end

@implementation MADMacViewerViewController

+ (NSString *)statusMessageForPageCount:(NSUInteger)pageCount
							   rowCount:(NSUInteger)rowCount {
	return [self statusMessageForPageCount:pageCount rowCount:rowCount locale:nil];
}

+ (NSString *)statusMessageForPageCount:(NSUInteger)pageCount
							   rowCount:(NSUInteger)rowCount
								 locale:(nullable NSLocale *)locale {
	return [self statusMessageForPageCount:pageCount rowCount:rowCount isFreshRefresh:YES refreshDate:nil locale:locale bundle:nil];
}

+ (NSString *)statusMessageForPageCount:(NSUInteger)pageCount
							   rowCount:(NSUInteger)rowCount
						  isFreshRefresh:(BOOL)isFreshRefresh
							refreshDate:(nullable NSDate *)refreshDate
								 locale:(nullable NSLocale *)locale
								 bundle:(nullable NSBundle *)bundle {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	NSString *pages = MADViewerGroupedNumber((unsigned long long)pageCount, effective);
	NSString *rows = MADViewerGroupedNumber((unsigned long long)rowCount, effective);
	if (isFreshRefresh) {
		NSString *format = MADViewerLocalizedString(@"%1$lld pages · %2$lld report rows",
			NSLocalizedString(@"%1$lld pages · %2$lld report rows", @"Viewer status line after rendering. Argument 1 selects singular/plural for the page count, argument 2 for the report row count; argument 3 is the grouped page count and argument 4 the grouped report row count."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective,
				(long long)pageCount, (long long)rowCount, pages, rows];
	}
	if (refreshDate != nil) {
		NSString *format = MADViewerLocalizedString(@"%1$lld pages · %2$lld report rows · Refreshed %5$@",
			NSLocalizedString(@"%1$lld pages · %2$lld report rows · Refreshed %5$@", @"Viewer status line for a previously published result with a verified refresh time. Argument 1 selects singular/plural for the page count, argument 2 for the report row count; argument 3 is the grouped page count, argument 4 the grouped report row count, and argument 5 the localized refresh date and time."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective,
				(long long)pageCount, (long long)rowCount, pages, rows,
				MADViewerFormattedRefreshDate(refreshDate, effective, nil)];
	}
	NSString *format = MADViewerLocalizedString(@"%1$lld pages · %2$lld report rows · Refresh time unavailable",
		NSLocalizedString(@"%1$lld pages · %2$lld report rows · Refresh time unavailable", @"Viewer status line for a previously published result whose refresh time is unknown. Argument 1 selects singular/plural for the page count, argument 2 for the report row count; argument 3 is the grouped page count and argument 4 the grouped report row count."), locale, bundle);
	return [[NSString alloc] initWithFormat:format locale:effective,
			(long long)pageCount, (long long)rowCount, pages, rows];
}

+ (NSString *)gridStatusMessageForRowCount:(NSUInteger)rowCount
							isFreshRefresh:(BOOL)isFreshRefresh
							  refreshDate:(nullable NSDate *)refreshDate
								   locale:(nullable NSLocale *)locale
								   bundle:(nullable NSBundle *)bundle {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	NSString *rows = MADViewerGroupedNumber((unsigned long long)rowCount, effective);
	if (isFreshRefresh) {
		NSString *format = MADViewerLocalizedString(@"No report layout; showing %1$lld report rows.",
			NSLocalizedString(@"No report layout; showing %1$lld report rows.", @"Viewer status line when a node with no layout is shown as a row grid. Argument 1 selects singular/plural; argument 2 is the grouped row count."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective, (long long)rowCount, rows];
	}
	if (refreshDate != nil) {
		NSString *format = MADViewerLocalizedString(@"No report layout; showing %1$lld report rows · Refreshed %3$@",
			NSLocalizedString(@"No report layout; showing %1$lld report rows · Refreshed %3$@", @"Viewer status line for a row grid from a previously published result with a verified refresh time. Argument 1 selects singular/plural, argument 2 is the grouped row count, argument 3 the localized refresh date and time."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective,
				(long long)rowCount, rows,
				MADViewerFormattedRefreshDate(refreshDate, effective, nil)];
	}
	NSString *format = MADViewerLocalizedString(@"No report layout; showing %1$lld report rows · Refresh time unavailable",
		NSLocalizedString(@"No report layout; showing %1$lld report rows · Refresh time unavailable", @"Viewer status line for a row grid from a previously published result whose refresh time is unknown. Argument 1 selects singular/plural; argument 2 is the grouped row count."), locale, bundle);
	return [[NSString alloc] initWithFormat:format locale:effective, (long long)rowCount, rows];
}

+ (NSString *)failureStatusMessageForError:(nullable NSError *) __unused error
						 hasPreviousResult:(BOOL)hasPreviousResult
					   previousRefreshDate:(nullable NSDate *)previousRefreshDate
									locale:(nullable NSLocale *)locale
									bundle:(nullable NSBundle *)bundle {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	if (!hasPreviousResult) {
		return MADViewerLocalizedString(@"Refresh failed.",
			NSLocalizedString(@"Refresh failed.", @"Viewer status line: the refresh failed with no more specific reason."), locale, bundle);
	}
	if (previousRefreshDate != nil) {
		NSString *format = MADViewerLocalizedString(@"Showing previous result — refresh failed · Refreshed %1$@",
			NSLocalizedString(@"Showing previous result — refresh failed · Refreshed %1$@", @"Viewer status line when a refresh fails and the previous result is still shown. %1$@ is the verified refresh date and time of the previous result; the specific error is shown as the status detail and in the refresh alert."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective,
				MADViewerFormattedRefreshDate(previousRefreshDate, effective, nil)];
	}
	return MADViewerLocalizedString(@"Showing previous result — refresh failed · Refresh time unavailable",
		NSLocalizedString(@"Showing previous result — refresh failed · Refresh time unavailable", @"Viewer status line when a refresh fails and the previous result is still shown but its refresh time is unknown; the specific error is shown as the status detail and in the refresh alert."), locale, bundle);
}

+ (NSString *)cancellationStatusMessageWithPreviousResult:(BOOL)hasPreviousResult
									  previousRefreshDate:(nullable NSDate *)previousRefreshDate
												   locale:(nullable NSLocale *)locale
												   bundle:(nullable NSBundle *)bundle {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	if (!hasPreviousResult) {
		return MADViewerLocalizedString(@"Refresh cancelled.",
			NSLocalizedString(@"Refresh cancelled.", @"Viewer status line when a refresh is cancelled and no previous result is available."), locale, bundle);
	}
	if (previousRefreshDate != nil) {
		NSString *format = MADViewerLocalizedString(@"Showing previous result — refresh cancelled · Refreshed %1$@",
			NSLocalizedString(@"Showing previous result — refresh cancelled · Refreshed %1$@", @"Viewer status line when a refresh is cancelled and the previous result is still shown. %1$@ is the verified refresh date and time of the previous result."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective,
				MADViewerFormattedRefreshDate(previousRefreshDate, effective, nil)];
	}
	return MADViewerLocalizedString(@"Showing previous result — refresh cancelled · Refresh time unavailable",
		NSLocalizedString(@"Showing previous result — refresh cancelled · Refresh time unavailable", @"Viewer status line when a refresh is cancelled and the previous result is still shown but its refresh time is unknown."), locale, bundle);
}

+ (NSString *)verificationFailureStatusMessageForPageCount:(NSUInteger) __unused pageCount
												   rowCount:(NSUInteger) __unused rowCount
												refreshDate:(nullable NSDate *)refreshDate
													 locale:(nullable NSLocale *)locale
													 bundle:(nullable NSBundle *)bundle {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	if (refreshDate != nil) {
		NSString *format = MADViewerLocalizedString(@"Showing previous result — verification failed · Refreshed %1$@",
			NSLocalizedString(@"Showing previous result — verification failed · Refreshed %1$@", @"Viewer status line when a saved result is shown but its publication identity could not be verified. %1$@ is the result's refresh date and time."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective,
				MADViewerFormattedRefreshDate(refreshDate, effective, nil)];
	}
	return MADViewerLocalizedString(@"Showing previous result — verification failed · Refresh time unavailable",
		NSLocalizedString(@"Showing previous result — verification failed · Refresh time unavailable", @"Viewer status line when a saved result is shown but its publication identity could not be verified and its refresh time is unknown."), locale, bundle);
}

+ (NSString *)gridVerificationFailureStatusMessageForRowCount:(NSUInteger)rowCount
												  refreshDate:(nullable NSDate *)refreshDate
													   locale:(nullable NSLocale *)locale
													   bundle:(nullable NSBundle *)bundle {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	NSString *rows = MADViewerGroupedNumber((unsigned long long)rowCount, effective);
	if (refreshDate != nil) {
		NSString *format = MADViewerLocalizedString(@"No report layout; showing %1$lld report rows — verification failed · Refreshed %3$@",
			NSLocalizedString(@"No report layout; showing %1$lld report rows — verification failed · Refreshed %3$@", @"Viewer status line for a row grid from an unverified saved result with a refresh time. Argument 1 selects singular/plural, argument 2 is the grouped row count, argument 3 is the localized refresh date and time."), locale, bundle);
		return [[NSString alloc] initWithFormat:format locale:effective,
				(long long)rowCount, rows, MADViewerFormattedRefreshDate(refreshDate, effective, nil)];
	}
	NSString *format = MADViewerLocalizedString(@"No report layout; showing %1$lld report rows — verification failed · Refresh time unavailable",
		NSLocalizedString(@"No report layout; showing %1$lld report rows — verification failed · Refresh time unavailable", @"Viewer status line for a row grid from an unverified saved result whose refresh time is unknown. Argument 1 selects singular/plural, argument 2 is the grouped row count."), locale, bundle);
	return [[NSString alloc] initWithFormat:format locale:effective, (long long)rowCount, rows];
}

+ (NSString *)friendlyTitleForExporterFormat:(NSString *)formatName extension:(NSString *)ext {
	if ([formatName isEqualToString:@"pdf"]) return [[NSString alloc] initWithFormat:NSLocalizedString(@"PDF Document (.%@)", @"Export format menu: PDF. Keep PDF and the file extension. %@ is the extension."), ext];
	if ([formatName isEqualToString:@"html"]) return [[NSString alloc] initWithFormat:NSLocalizedString(@"HTML Page (.%@)", @"Export format menu: one HTML page. Keep HTML and the file extension. %@ is the extension."), ext];
	if ([formatName isEqualToString:@"html-flow"]) return [[NSString alloc] initWithFormat:NSLocalizedString(@"HTML Flow (.%@)", @"Export format menu: flowing HTML. Keep HTML and the file extension. %@ is the extension."), ext];
	if ([formatName isEqualToString:@"csv"]) return [[NSString alloc] initWithFormat:NSLocalizedString(@"CSV Spreadsheet (.%@)", @"Export format menu: CSV. Keep CSV and the file extension. %@ is the extension."), ext];
	if ([formatName isEqualToString:@"json"]) return [[NSString alloc] initWithFormat:NSLocalizedString(@"JSON Data (.%@)", @"Export format menu: JSON data. Keep JSON and the file extension. %@ is the extension."), ext];
	if ([formatName isEqualToString:@"json-report"]) return [[NSString alloc] initWithFormat:NSLocalizedString(@"JSON Full Report (.%@)", @"Export format menu: JSON with layout. Keep JSON and the file extension. %@ is the extension."), ext];
	if ([formatName isEqualToString:@"text"]) return [[NSString alloc] initWithFormat:NSLocalizedString(@"Plain Text (.%@)", @"Export format menu: plain text. %@ is the file extension."), ext];
	return [[NSString alloc] initWithFormat:NSLocalizedString(@"%1$@ (%2$@)", @"Export format menu fallback. %1$@ is the upper-cased format identifier, %2$@ is the file extension."), formatName.uppercaseString, ext];
}

- (instancetype)initWithDocument:(MADMacDocument *)document {
	if (self = [super initWithNibName:nil bundle:nil]) {
		_document = document;
		_exporterClasses = [MADReportExporterRegistry registeredExporterClasses] ?: @[];
		_selectedPaperType = MTPaperTypeLetter;
		_renderedPaperType = MTPaperTypeLetter;
		_renderedPaperSize = [MTPaper sizeForType:MTPaperTypeLetter];
		_zoomScale = 1.0;
		if (document.headlessDocument != nil) {
			[document.headlessDocument setPaperType:MTPaperTypeLetter];
		}
	}
	return self;
}

- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	[_tipBar removeObserver:self forKeyPath:@"hidden" context:NULL];
}

- (void)setDocument:(nullable MADMacDocument *)document {
	if (_document == document) return;
	if (self.isViewLoaded) [self unregisterDocumentObserversForDocument:_document];
	[self invalidateRefreshStateForDocumentChange];
	_document = document;
	if (self.isViewLoaded) {
		[self registerDocumentObserversForDocument:_document];
	}
}

- (void)invalidateRefreshStateForDocumentChange {
	self.refreshGeneration += 1;
	self.activeRefreshGeneration = 0;
	self.activeDocumentRefreshGeneration = 0;
	self.lastDocumentRefreshGeneration = 0;
	[_spinner stopAnimation:nil];
	self.lastRefreshError = nil;
	self.displayedResult = nil;
	self.displayedNodeName = nil;
	self.displayedTelemetry = nil;
	self.displayedReportRows = 0;
	self.displayedPageCount = 0;
	self.displayedPagesKnown = NO;
	self.displayedUsesRowGrid = NO;
}

- (void)registerDocumentObserversForDocument:(nullable MADMacDocument *)document {
	if (document == nil) return;
	NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
	[center addObserver:self
			   selector:@selector(handleDocumentReplaced:)
				   name:@"MADMacDocumentDidReplaceHeadlessNotification"
				 object:document];
	[center addObserver:self
			   selector:@selector(handleDocumentRefreshed:)
				   name:MADMacDocumentDidRefreshNotification
				 object:document];
	[center addObserver:self
			   selector:@selector(handleDocumentSelectionChanged:)
				   name:MADMacDocumentDidSelectQueryNotification
				 object:document];
}

- (void)unregisterDocumentObserversForDocument:(nullable MADMacDocument *)document {
	if (document == nil) return;
	NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
	[center removeObserver:self name:@"MADMacDocumentDidReplaceHeadlessNotification" object:document];
	[center removeObserver:self name:MADMacDocumentDidRefreshNotification object:document];
	[center removeObserver:self name:MADMacDocumentDidSelectQueryNotification object:document];
}

- (void)updateViewerContentFrames {
	if (self.view == nil) return;
	CGFloat width = NSWidth(self.view.bounds);
	CGFloat height = NSHeight(self.view.bounds);
	CGFloat tipHeight = (_tipBar != nil && !_tipBar.hidden) ? kViewerTipBarHeight : 0.0;
	NSRect content = NSMakeRect(0.0,
								kViewerBottomStatusBarHeight,
								width,
								height - kViewerTopToolbarHeight - kViewerBottomStatusBarHeight - tipHeight);
	if (_pdfView != nil) _pdfView.frame = content;
	if (_rowGridScrollView != nil) _rowGridScrollView.frame = content;
	if (_emptyStateView != nil) _emptyStateView.frame = content;
}

- (void)viewDidLayout {
	[super viewDidLayout];
	[self updateViewerContentFrames];
}

- (void)observeValueForKeyPath:(nullable NSString *)keyPath
					  ofObject:(nullable id)object
						change:(nullable NSDictionary<NSKeyValueChangeKey, id> *)__unused change
					   context:(nullable void *)__unused context {
	if (object == _tipBar && [keyPath isEqualToString:@"hidden"]) {
		[self updateViewerContentFrames];
	}
}

- (void)loadView {
	NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1180, 740)];
	root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

	// 1. Top Toolbar: the three primary actions, plus a quiet overflow for the rest.
	NSView *topBar = [[NSView alloc] initWithFrame:NSMakeRect(0, 740 - kViewerTopToolbarHeight, 1180, kViewerTopToolbarHeight)];
	topBar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
	topBar.wantsLayer = YES;
	topBar.layer.backgroundColor = [NSColor windowBackgroundColor].CGColor;

	NSBox *topSep = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, 1180, 1)];
	topSep.boxType = NSBoxSeparator;
	topSep.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
	[topBar addSubview:topSep];

	_refreshButton = [NSButton buttonWithTitle:NSLocalizedString(@"Refresh", @"Viewer button that re-runs the query and re-renders the report.")
										target:self
										action:@selector(refreshReportAction:)];
	_refreshButton.image = MADViewerSymbolImage(@"arrow.clockwise", NSLocalizedString(@"Refresh Report", @"Accessibility description for the refresh button icon."));
	_refreshButton.imagePosition = NSImageLeft;
	_refreshButton.bezelStyle = NSBezelStyleRounded;
	_refreshButton.bezelColor = [NSColor controlAccentColor];
	_refreshButton.toolTip = NSLocalizedString(@"Run the query and render the report (⌘R).", @"Tooltip for the viewer refresh button.");
	_refreshButton.accessibilityLabel = NSLocalizedString(@"Refresh Report", @"Accessibility label for the viewer refresh button.");

	_printButton = [NSButton buttonWithTitle:NSLocalizedString(@"Print…", @"Viewer button that prints the rendered report.")
									  target:self
									  action:@selector(printReportAction:)];
	_printButton.image = MADViewerSymbolImage(@"printer", NSLocalizedString(@"Print Report", @"Accessibility description for the print button icon."));
	_printButton.imagePosition = NSImageLeft;
	_printButton.bezelStyle = NSBezelStyleRounded;
	_printButton.toolTip = NSLocalizedString(@"Print the rendered report (⌘P).", @"Tooltip for the viewer print button.");
	_printButton.accessibilityLabel = NSLocalizedString(@"Print Report", @"Accessibility label for the viewer print button.");

	_exportButton = [NSButton buttonWithTitle:NSLocalizedString(@"Export…", @"Viewer button that exports the rendered report.")
									   target:self
									   action:@selector(exportReportAction:)];
	_exportButton.image = MADViewerSymbolImage(@"square.and.arrow.up", NSLocalizedString(@"Export Report", @"Accessibility description for the export button icon."));
	_exportButton.imagePosition = NSImageLeft;
	_exportButton.bezelStyle = NSBezelStyleRounded;
	_exportButton.toolTip = NSLocalizedString(@"Export the report as PDF, HTML, CSV, JSON, or text (⌘E).", @"Tooltip for the viewer export button.");
	_exportButton.accessibilityLabel = NSLocalizedString(@"Export Report", @"Accessibility label for the viewer export button.");

	_connectionButton = [NSButton buttonWithImage:MADViewerSymbolImage(@"ellipsis.circle", NSLocalizedString(@"More", @"Accessibility description for the viewer overflow button."))
										   target:self
										   action:@selector(showOverflowMenu:)];
	_connectionButton.bezelStyle = NSBezelStyleRounded;
	_connectionButton.imagePosition = NSImageOnly;
	_connectionButton.toolTip = NSLocalizedString(@"More report actions.", @"Tooltip for the viewer overflow button.");
	_connectionButton.accessibilityLabel = NSLocalizedString(@"More Report Actions", @"Accessibility label for the viewer overflow button.");
	_overflowButton = _connectionButton;

	NSView *spacer = [[NSView alloc] initWithFrame:NSZeroRect];
	[spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSStackView *topStack = [NSStackView stackViewWithViews:@[
		_refreshButton, spacer, _printButton, _exportButton, _connectionButton
	]];
	topStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	topStack.spacing = 8;
	topStack.alignment = NSLayoutAttributeCenterY;
	topStack.edgeInsets = NSEdgeInsetsMake(6, 14, 6, 14);
	topStack.frame = topBar.bounds;
	topStack.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	[topBar addSubview:topStack];

	// 2. Center: a framed fixed-size paginated report, or the row grid for a node with no layout.
	NSRect pdfFrame = NSMakeRect(0,
								 kViewerBottomStatusBarHeight,
								 1180,
								 740 - kViewerTopToolbarHeight - kViewerBottomStatusBarHeight);
	_pdfView = [[PDFView alloc] initWithFrame:pdfFrame];
	_pdfView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	_pdfView.autoScales = NO;
	_pdfView.displayMode = kPDFDisplaySinglePageContinuous;
	_pdfView.displaysPageBreaks = YES;
	_pdfView.pageBreakMargins = NSEdgeInsetsMake(24.0, 24.0, 24.0, 24.0);
	_pdfView.minScaleFactor = 0.25;
	_pdfView.maxScaleFactor = 4.0;
	_pdfView.scaleFactor = _zoomScale;
	_pdfView.backgroundColor = [NSColor underPageBackgroundColor];

	[[NSNotificationCenter defaultCenter] addObserver:self
											 selector:@selector(pdfViewScaleChanged:)
												 name:PDFViewScaleChangedNotification
											   object:_pdfView];
	[[NSNotificationCenter defaultCenter] addObserver:self
											 selector:@selector(pdfViewPageChanged:)
												 name:PDFViewPageChangedNotification
											   object:_pdfView];

	_rowGridView = [[NSTableView alloc] initWithFrame:pdfFrame];
	_rowGridView.usesAlternatingRowBackgroundColors = YES;
	_rowGridView.rowHeight = 22.0;
	_rowGridView.allowsMultipleSelection = YES;
	_rowGridView.dataSource = self;
	_rowGridView.delegate = self;

	_rowGridScrollView = [[NSScrollView alloc] initWithFrame:pdfFrame];
	_rowGridScrollView.documentView = _rowGridView;
	_rowGridScrollView.hasVerticalScroller = YES;
	_rowGridScrollView.hasHorizontalScroller = YES;
	_rowGridScrollView.autohidesScrollers = YES;
	_rowGridScrollView.borderType = NSBezelBorder;
	_rowGridScrollView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	_rowGridScrollView.hidden = YES;

	// 3. Bottom Status Bar: status on the left, page/zoom/paper controls on the right.
	_statusBarView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1180, kViewerBottomStatusBarHeight)];
	_statusBarView.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
	_statusBarView.wantsLayer = YES;
	_statusBarView.layer.backgroundColor = [NSColor windowBackgroundColor].CGColor;

	NSBox *bottomSep = [[NSBox alloc] initWithFrame:NSMakeRect(0, kViewerBottomStatusBarHeight - 1.0, 1180, 1.0)];
	bottomSep.boxType = NSBoxSeparator;
	bottomSep.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
	[_statusBarView addSubview:bottomSep];

	_spinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 14, 14)];
	_spinner.style = NSProgressIndicatorStyleSpinning;
	_spinner.controlSize = NSControlSizeSmall;
	_spinner.displayedWhenStopped = NO;

	_statusLabel = [NSTextField labelWithString:NSLocalizedString(@"Not yet refreshed. Click “Refresh” to query the database and render the report.", @"Viewer status line before the first refresh. The quoted word matches the Refresh button.")];
	_statusLabel.font = [NSFont systemFontOfSize:11.5];
	_statusLabel.textColor = [NSColor secondaryLabelColor];
	_statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
	_statusLabel.accessibilityRole = NSAccessibilityStaticTextRole;
	_statusLabel.accessibilityLabel = NSLocalizedString(@"Report Status", @"Accessibility label for the viewer status line.");
	_statusLabel.accessibilityValue = _statusLabel.stringValue;
	_statusLabel.accessibilityHelp = NSLocalizedString(@"Open More Report Actions and choose Refresh Details… to review refresh time, sources, rows received, and timings.", @"Accessibility help for the viewer status line describing the refresh details affordance.");

	_zoomOutButton = [NSButton buttonWithImage:MADViewerSymbolImage(@"minus.magnifyingglass", NSLocalizedString(@"Zoom Out", @"Accessibility description for the zoom-out icon."))
										target:self
										action:@selector(zoomOutAction:)];
	_zoomOutButton.bezelStyle = NSBezelStyleRounded;
	_zoomOutButton.controlSize = NSControlSizeSmall;
	_zoomOutButton.toolTip = NSLocalizedString(@"Zoom Out", @"Tooltip for the zoom-out button.");
	_zoomOutButton.accessibilityLabel = NSLocalizedString(@"Zoom Out", @"Accessibility label for the zoom-out button.");

	_zoomLabelButton = [NSButton buttonWithTitle:@"100%"
										  target:self
										  action:@selector(zoomActualSizeAction:)];
	_zoomLabelButton.bezelStyle = NSBezelStyleRounded;
	_zoomLabelButton.controlSize = NSControlSizeSmall;
	_zoomLabelButton.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium];
	_zoomLabelButton.toolTip = NSLocalizedString(@"Reset Zoom to 100% (Actual Page Size)", @"Tooltip for the zoom percentage button.");
	_zoomLabelButton.accessibilityLabel = NSLocalizedString(@"Reset Zoom", @"Accessibility label for the zoom percentage button.");

	_zoomInButton = [NSButton buttonWithImage:MADViewerSymbolImage(@"plus.magnifyingglass", NSLocalizedString(@"Zoom In", @"Accessibility description for the zoom-in icon."))
									   target:self
									   action:@selector(zoomInAction:)];
	_zoomInButton.bezelStyle = NSBezelStyleRounded;
	_zoomInButton.controlSize = NSControlSizeSmall;
	_zoomInButton.toolTip = NSLocalizedString(@"Zoom In", @"Tooltip for the zoom-in button.");
	_zoomInButton.accessibilityLabel = NSLocalizedString(@"Zoom In", @"Accessibility label for the zoom-in button.");

	_prevPageButton = [NSButton buttonWithImage:MADViewerSymbolImage(@"chevron.left", NSLocalizedString(@"Previous Page", @"Accessibility description for the previous-page icon."))
										 target:self
										 action:@selector(previousPageAction:)];
	_prevPageButton.bezelStyle = NSBezelStyleRounded;
	_prevPageButton.controlSize = NSControlSizeSmall;
	_prevPageButton.toolTip = NSLocalizedString(@"Previous Page", @"Tooltip for the previous-page button.");
	_prevPageButton.accessibilityLabel = NSLocalizedString(@"Previous Page", @"Accessibility label for the previous-page button.");

	_pageNumberLabel = [NSTextField labelWithString:NSLocalizedString(@"Page 0 of 0", @"Viewer page-number placeholder before a report is rendered.")];
	_pageNumberLabel.font = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightRegular];
	_pageNumberLabel.textColor = [NSColor secondaryLabelColor];
	_pageNumberLabel.alignment = NSTextAlignmentCenter;
	_pageNumberLabel.accessibilityLabel = NSLocalizedString(@"Page Number", @"Accessibility label for the viewer page-number label.");

	_nextPageButton = [NSButton buttonWithImage:MADViewerSymbolImage(@"chevron.right", NSLocalizedString(@"Next Page", @"Accessibility description for the next-page icon."))
										 target:self
										 action:@selector(nextPageAction:)];
	_nextPageButton.bezelStyle = NSBezelStyleRounded;
	_nextPageButton.controlSize = NSControlSizeSmall;
	_nextPageButton.toolTip = NSLocalizedString(@"Next Page", @"Tooltip for the next-page button.");
	_nextPageButton.accessibilityLabel = NSLocalizedString(@"Next Page", @"Accessibility label for the next-page button.");

	_pageSizePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	_pageSizePopup.target = self;
	_pageSizePopup.action = @selector(pageSizePopupChanged:);
	_pageSizePopup.controlSize = NSControlSizeSmall;
	_pageSizePopup.font = [NSFont systemFontOfSize:10.5];
	_pageSizePopup.toolTip = NSLocalizedString(@"Choose the paper size, then refresh to render at that size.", @"Tooltip for the viewer paper-size popup.");
	_pageSizePopup.accessibilityLabel = NSLocalizedString(@"Page Size", @"Accessibility label for the viewer paper-size popup.");
	for (NSNumber *typeNum in [MTPaper standardPaperTypes]) {
		MTPaperType type = (MTPaperType)typeNum.integerValue;
		NSString *title = [MTPaper displayNameForPaperType:type];
		[_pageSizePopup addItemWithTitle:title];
		_pageSizePopup.lastItem.representedObject = typeNum;
	}
	[self syncPageSizePopupSelection];

	_paperStatusLabel = [NSTextField labelWithString:[[NSString alloc] initWithFormat:NSLocalizedString(@"Rendered Page Size: %@", @"Viewer status line. %@ is a paper name such as A4."), [MTPaper displayNameForPaperType:_renderedPaperType]]];
	_paperStatusLabel.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
	_paperStatusLabel.textColor = [NSColor tertiaryLabelColor];
	_paperStatusLabel.accessibilityLabel = _paperStatusLabel.stringValue;
	[_paperStatusLabel setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSView *statusSpacer = [[NSView alloc] initWithFrame:NSZeroRect];
	[statusSpacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSBox *zoomSep = [[NSBox alloc] init];
	zoomSep.boxType = NSBoxSeparator;
	[zoomSep.widthAnchor constraintEqualToConstant:1.0].active = YES;
	[zoomSep.heightAnchor constraintEqualToConstant:14.0].active = YES;
	NSBox *pageSep = [[NSBox alloc] init];
	pageSep.boxType = NSBoxSeparator;
	[pageSep.widthAnchor constraintEqualToConstant:1.0].active = YES;
	[pageSep.heightAnchor constraintEqualToConstant:14.0].active = YES;

	_pageControlsStack = [NSStackView stackViewWithViews:@[
		_zoomOutButton, _zoomLabelButton, _zoomInButton, zoomSep,
		_prevPageButton, _pageNumberLabel, _nextPageButton, pageSep,
		_pageSizePopup, _paperStatusLabel
	]];
	_pageControlsStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	_pageControlsStack.spacing = 5.0;
	_pageControlsStack.alignment = NSLayoutAttributeCenterY;
	_pageControlsStack.translatesAutoresizingMaskIntoConstraints = NO;

	NSStackView *statusStack = [NSStackView stackViewWithViews:@[
		_spinner, _statusLabel, statusSpacer, _pageControlsStack
	]];
	statusStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	statusStack.spacing = 8;
	statusStack.alignment = NSLayoutAttributeCenterY;
	statusStack.edgeInsets = NSEdgeInsetsMake(2, 12, 2, 12);
	statusStack.frame = _statusBarView.bounds;
	statusStack.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	[_statusBarView addSubview:statusStack];

	// Centered native empty state over the blank content area only.  It is hidden
	// whenever pages, a row grid, or a document-less state is not applicable.
	_emptyStateView = [[NSView alloc] initWithFrame:pdfFrame];
	_emptyStateView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	_emptyStateView.hidden = YES;
	_emptyStateView.accessibilityRole = NSAccessibilityGroupRole;
	_emptyStateTitleLabel = [NSTextField labelWithString:@""];
	_emptyStateTitleLabel.font = [NSFont systemFontOfSize:15.0 weight:NSFontWeightSemibold];
	_emptyStateTitleLabel.textColor = [NSColor labelColor];
	_emptyStateTitleLabel.alignment = NSTextAlignmentCenter;
	_emptyStateTitleLabel.lineBreakMode = NSLineBreakByWordWrapping;
	_emptyStateTitleLabel.maximumNumberOfLines = 0;
	_emptyStateTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
	_emptyStateMessageLabel = [NSTextField labelWithString:@""];
	_emptyStateMessageLabel.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular];
	_emptyStateMessageLabel.textColor = [NSColor secondaryLabelColor];
	_emptyStateMessageLabel.alignment = NSTextAlignmentCenter;
	_emptyStateMessageLabel.lineBreakMode = NSLineBreakByWordWrapping;
	_emptyStateMessageLabel.maximumNumberOfLines = 0;
	_emptyStateMessageLabel.translatesAutoresizingMaskIntoConstraints = NO;
	_emptyStateRefreshButton = [NSButton buttonWithTitle:NSLocalizedString(@"Refresh Report", @"Viewer empty state button that runs the query and renders the report.")
												  target:self
												  action:@selector(refreshReportAction:)];
	_emptyStateRefreshButton.bezelStyle = NSBezelStyleRounded;
	_emptyStateRefreshButton.bezelColor = [NSColor controlAccentColor];
	_emptyStateRefreshButton.translatesAutoresizingMaskIntoConstraints = NO;
	_emptyStateRefreshButton.accessibilityLabel = NSLocalizedString(@"Refresh Report", @"Accessibility label for the viewer empty state refresh button.");
	_emptyStateRefreshButton.toolTip = NSLocalizedString(@"Run the query and render the report (⌘R).", @"Tooltip for the viewer refresh button.");
	NSStackView *emptyStack = [NSStackView stackViewWithViews:@[_emptyStateTitleLabel, _emptyStateMessageLabel, _emptyStateRefreshButton]];
	emptyStack.orientation = NSUserInterfaceLayoutOrientationVertical;
	emptyStack.alignment = NSLayoutAttributeCenterX;
	emptyStack.spacing = 10.0;
	emptyStack.translatesAutoresizingMaskIntoConstraints = NO;
	[_emptyStateView addSubview:emptyStack];
	[NSLayoutConstraint activateConstraints:@[
		[emptyStack.centerXAnchor constraintEqualToAnchor:_emptyStateView.centerXAnchor],
		[emptyStack.centerYAnchor constraintEqualToAnchor:_emptyStateView.centerYAnchor],
		[emptyStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:_emptyStateView.leadingAnchor constant:40.0],
		[emptyStack.trailingAnchor constraintLessThanOrEqualToAnchor:_emptyStateView.trailingAnchor constant:-40.0],
		[emptyStack.widthAnchor constraintLessThanOrEqualToConstant:460.0],
		[_emptyStateTitleLabel.widthAnchor constraintLessThanOrEqualToAnchor:emptyStack.widthAnchor],
		[_emptyStateTitleLabel.widthAnchor constraintLessThanOrEqualToConstant:420.0],
		[_emptyStateMessageLabel.widthAnchor constraintLessThanOrEqualToAnchor:emptyStack.widthAnchor],
		[_emptyStateMessageLabel.widthAnchor constraintLessThanOrEqualToConstant:420.0]
	]];

	[root addSubview:topBar];
	[root addSubview:_pdfView];
	[root addSubview:_rowGridScrollView];
	[root addSubview:_emptyStateView];
	[root addSubview:_statusBarView];

	_tipBar = [MADMacTipBar tipBarWithIdentifier:@"viewer"
											text:NSLocalizedString(@"Start here: press Refresh to run the query. Use the bottom bar to zoom, page through, or change the paper size.", @"First-run tip in the viewer workspace.")];
	_tipBar.frame = NSMakeRect(0.0, 740.0 - kViewerTopToolbarHeight - kViewerTipBarHeight, 1180.0, kViewerTipBarHeight);
	_tipBar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
	[root addSubview:_tipBar];

	self.view = root;

	// The tip bar occupies the top strip of the workspace.  A paged PDF has its own
	// top margin, but the row grid's header is hard against its top edge; keep the
	// content frame below the tip so the header is never drawn under the tip text.
	[self updateViewerContentFrames];
	[_tipBar addObserver:self
			  forKeyPath:@"hidden"
				 options:NSKeyValueObservingOptionNew
				 context:NULL];
}

- (void)viewDidLoad {
	[super viewDidLoad];
	[self registerDocumentObserversForDocument:_document];
	[self reloadPreview];
}

- (void)handleDocumentReplaced:(NSNotification *) __unused note {
	[self invalidateRefreshStateForDocumentChange];
	if (_document.headlessDocument != nil) {
		[_document.headlessDocument setPaperType:_renderedPaperType];
	}
	[self reloadPreview];
}

- (void)handleDocumentRefreshed:(NSNotification *)note {
	NSNumber *generationNumber = note.userInfo[MADMacDocumentRefreshGenerationKey];
	NSUInteger generation = generationNumber != nil ? generationNumber.unsignedIntegerValue : 0;
	if (generation != 0 && generation <= self.lastDocumentRefreshGeneration) return;
	if (self.activeRefreshGeneration != 0) {
		if (generation == 0 || generation < self.activeDocumentRefreshGeneration) return;
		// A Viewer-initiated refresh owns its own completion; do not repaint the old
		// status before that completion records the error or success.
		if (generation == self.activeDocumentRefreshGeneration) return;
		// A newer document refresh superseded the Viewer's request; release its
		// active state and show the newer refresh's outcome.
		self.activeRefreshGeneration = 0;
		self.activeDocumentRefreshGeneration = 0;
		[_spinner stopAnimation:nil];
	}
	if (generation != 0) self.lastDocumentRefreshGeneration = generation;
	NSError *error = note.userInfo[MADMacDocumentRefreshErrorKey];
	self.lastRefreshError = error;
	[self reloadPreview];
}

- (void)handleDocumentSelectionChanged:(NSNotification *) __unused note {
	// reloadPreview clears the previous node's PDF/grid first, so it never flashes.
	[self reloadPreview];
}

#pragma mark - Page Size Selection & Persistence

- (void)syncPageSizePopupSelection {
	if (_pageSizePopup == nil) return;
	for (NSMenuItem *item in _pageSizePopup.itemArray) {
		NSNumber *num = item.representedObject;
		if (num != nil && (MTPaperType)num.integerValue == _selectedPaperType) {
			[_pageSizePopup selectItem:item];
			return;
		}
	}
}

- (void)selectPaperType:(MTPaperType)paperType {
	_selectedPaperType = paperType;
	[self syncPageSizePopupSelection];
}

- (void)pageSizePopupChanged:(NSPopUpButton *)sender {
	NSNumber *typeNum = sender.selectedItem.representedObject;
	if (typeNum != nil) {
		_selectedPaperType = (MTPaperType)typeNum.integerValue;
	}
}

#pragma mark - Zoom & Page Navigation

- (void)setZoomScale:(CGFloat)zoomScale {
	CGFloat clamped = MAX(0.25, MIN(4.0, zoomScale));
	_zoomScale = clamped;
	if (_pdfView != nil) {
		_pdfView.autoScales = NO;
		_pdfView.scaleFactor = clamped;
	}
	[self updateZoomAndPageControls];
}

- (void)zoomInAction:(id) __unused sender {
	[self setZoomScale:(_zoomScale * 1.25)];
}

- (void)zoomOutAction:(id) __unused sender {
	[self setZoomScale:(_zoomScale / 1.25)];
}

- (void)zoomActualSizeAction:(id) __unused sender {
	[self setZoomScale:1.0];
}

- (void)previousPageAction:(id) __unused sender {
	if (_pdfView.canGoToPreviousPage) {
		[_pdfView goToPreviousPage:nil];
		[self updateZoomAndPageControls];
	}
}

- (void)nextPageAction:(id) __unused sender {
	if (_pdfView.canGoToNextPage) {
		[_pdfView goToNextPage:nil];
		[self updateZoomAndPageControls];
	}
}

- (void)pdfViewScaleChanged:(NSNotification *) __unused note {
	if (_pdfView != nil && !_pdfView.autoScales && _pdfView.scaleFactor > 0.0) {
		_zoomScale = _pdfView.scaleFactor;
		[self updateZoomAndPageControls];
	}
}

- (void)pdfViewPageChanged:(NSNotification *) __unused note {
	[self updateZoomAndPageControls];
}

- (void)updateZoomAndPageControls {
	NSInteger pct = (NSInteger)llround(_zoomScale * 100.0);
	_zoomLabelButton.title = [NSString stringWithFormat:@"%ld%%", (long)pct];
	BOOL grid = [self isShowingRowGrid];
	_zoomOutButton.enabled = !grid;
	_zoomLabelButton.enabled = !grid;
	_zoomInButton.enabled = !grid;

	PDFDocument *pdfDoc = _pdfView.document;
	NSUInteger totalPages = pdfDoc != nil ? pdfDoc.pageCount : 0;
	if (totalPages == 0) {
		_pageNumberLabel.stringValue = NSLocalizedString(@"Page 0 of 0", @"Viewer page-number placeholder before a report is rendered.");
		_prevPageButton.enabled = NO;
		_nextPageButton.enabled = NO;
	} else {
		PDFPage *curPage = _pdfView.currentPage;
		NSUInteger curIdx = curPage != nil ? [pdfDoc indexForPage:curPage] + 1 : 1;
		_pageNumberLabel.stringValue = [[NSString alloc] initWithFormat:NSLocalizedString(@"Page %1$lu of %2$lu", @"Viewer page-number label. %1$lu is the current page, %2$lu the total."),
										(unsigned long)curIdx,
										(unsigned long)totalPages];
		_prevPageButton.enabled = _pdfView.canGoToPreviousPage;
		_nextPageButton.enabled = _pdfView.canGoToNextPage;
	}
	_paperStatusLabel.stringValue = [[NSString alloc] initWithFormat:NSLocalizedString(@"Rendered Page Size: %@", @"Viewer status line. %@ is a paper name such as A4."),
									 [MTPaper displayNameForPaperType:_renderedPaperType]];
}

#pragma mark - Refresh & Render

- (NSString *)formattedMessageForError:(nullable NSError *)error fallback:(NSString *)fallback {
	if (error == nil) {
		return fallback;
	}
	NSString *desc = error.localizedDescription ?: fallback;
	NSString *reason = error.localizedFailureReason;
	if (reason.length > 0 && ![reason isEqualToString:desc] && ![desc containsString:reason]) {
		return [NSString stringWithFormat:@"%@ — %@", desc, reason];
	}
	return desc;
}

- (BOOL)isAuthenticationError:(nullable NSError *)error {
	if (error == nil) {
		return NO;
	}
	if ([error.domain isEqualToString:@"com.everydayapps.operation.refresh"] && error.code == 3) {
		return YES;
	}
	NSString *combined = [[NSString stringWithFormat:@"%@ %@",
						   error.localizedDescription ?: @"",
						   error.localizedFailureReason ?: @""] lowercaseString];
	return ([combined containsString:@"access denied"] ||
			[combined containsString:@"authentication"] ||
			[combined containsString:@"password"] ||
			[combined containsString:@"login failed"] ||
			[combined containsString:@"credentials"] ||
			[combined containsString:@"fe_sendauth"]);
}

- (NSMenu *)buildOverflowMenu {
	NSMenu *menu = [[NSMenu alloc] initWithTitle:NSLocalizedString(@"More Report Actions", @"Title of the viewer's overflow menu. Never shown to the user.")];
	menu.autoenablesItems = NO;

	NSMenuItem *details = [[NSMenuItem alloc] initWithTitle:NSLocalizedString(@"Refresh Details…", @"Viewer menu item that opens the refresh details sheet.")
													 action:@selector(showRefreshDetailsAction:)
											  keyEquivalent:@""];
	details.target = self;
	details.enabled = [self currentSelectionHasResult];
	details.toolTip = NSLocalizedString(@"Review refresh time, sources, rows received, and timings.", @"Tooltip for the viewer refresh details menu item.");
	details.accessibilityLabel = details.title;
	details.accessibilityHelp = details.toolTip;
	if (@available(macOS 11.0, *)) {
		details.image = MADViewerSymbolImage(@"info.circle", nil);
	}
	[menu addItem:details];

	NSMenuItem *connection = [[NSMenuItem alloc] initWithTitle:NSLocalizedString(@"Database Connection…", @"Viewer menu item that edits the database connection.")
													   action:@selector(editDatabaseConnectionAction:)
												keyEquivalent:@""];
	connection.target = self;
	connection.toolTip = NSLocalizedString(@"Edit the database connection settings.", @"Tooltip for the viewer connection menu item.");
	connection.accessibilityLabel = connection.title;
	connection.accessibilityHelp = connection.toolTip;
	if (@available(macOS 11.0, *)) {
		connection.image = MADViewerSymbolImage(@"cylinder.split.1x2", nil);
	}
	[menu addItem:connection];
	[menu addItem:[NSMenuItem separatorItem]];

	BOOL grid = [self isShowingRowGrid];
	NSArray<NSArray *> *rows = @[
		@[NSLocalizedString(@"Zoom In", @"Viewer menu item that zooms in."), NSStringFromSelector(@selector(zoomInAction:))],
		@[NSLocalizedString(@"Zoom Out", @"Viewer menu item that zooms out."), NSStringFromSelector(@selector(zoomOutAction:))],
		@[NSLocalizedString(@"Actual Size", @"Viewer menu item that resets zoom to 100%."), NSStringFromSelector(@selector(zoomActualSizeAction:))],
	];
	for (NSArray *row in rows) {
		NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:row[0] action:NSSelectorFromString(row[1]) keyEquivalent:@""];
		item.target = self;
		item.enabled = !grid;
		[menu addItem:item];
	}
	return menu;
}

- (void)showOverflowMenu:(NSView *)sender {
	NSMenu *menu = [self buildOverflowMenu];
	[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0.0, NSHeight(sender.bounds) + 2.0) inView:sender];
}

- (void)showRefreshDetailsAction:(nullable id) __unused sender {
	NSViewController *controller = [self makeRefreshDetailsController];
	if (controller == nil) return;
	MADMacRefreshDetails *details = self.currentRefreshDetails;
	NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560, 540)
												  styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
													backing:NSBackingStoreBuffered
													  defer:NO];
	sheet.title = details.title;
	sheet.releasedWhenClosed = NO;
	sheet.contentViewController = controller;
	[sheet setContentSize:NSMakeSize(560, 560)];
	sheet.accessibilityLabel = details.title;
	sheet.accessibilityRole = NSAccessibilityWindowRole;
	NSWindow *parent = self.view.window;
	if (parent != nil) {
		[parent beginSheet:sheet completionHandler:^(NSModalResponse __unused response) {
			self.activeRefreshDetailsWindow = nil;
		}];
		self.activeRefreshDetailsWindow = sheet;
	} else {
		self.activeRefreshDetailsWindow = sheet;
		[sheet center];
		[sheet makeKeyAndOrderFront:nil];
	}
}

- (void)editDatabaseConnectionAction:(nullable id) __unused sender {
	NSWindowController *wc = self.view.window.windowController;
	if ([wc isKindOfClass:[MADMacWindowController class]]) {
		__weak typeof(self) weakSelf = self;
		[(MADMacWindowController *)wc presentConnectionSettingsWithPrompt:nil onUpdated:^{
			[weakSelf performRefreshWithSuccessHandler:nil];
		}];
	}
}

- (void)setStatusMessage:(NSString *)message color:(NSColor *)color {
	[self setStatusMessage:message color:color detail:nil];
}

- (void)setStatusMessage:(NSString *)message color:(NSColor *)color detail:(nullable NSString *)detail {
	if (_statusLabel == nil) return;
	NSString *text = message ?: @"";
	NSString *help = NSLocalizedString(@"Open More Report Actions and choose Refresh Details… to review refresh time, sources, rows received, and timings.", @"Accessibility help for the viewer status line describing the refresh details affordance.");
	NSString *trimmedDetail = detail.length > 0 ? detail : nil;
	_statusLabel.stringValue = text;
	_statusLabel.textColor = color;
	_statusLabel.toolTip = trimmedDetail;
	_statusLabel.accessibilityLabel = NSLocalizedString(@"Report Status", @"Accessibility label for the viewer status line.");
	_statusLabel.accessibilityValue = text;
	_statusLabel.accessibilityHelp = trimmedDetail != nil ? [NSString stringWithFormat:@"%@ %@", trimmedDetail, help] : help;
	NSAccessibilityPostNotification(_statusLabel, NSAccessibilityValueChangedNotification);
}

- (nullable MADDataResult *)currentSelectionResult {
	if (_document == nil) return nil;
	return [_document resultForQuery:_document.selectedQuery];
}

- (BOOL)currentSelectionHasResult {
	return [self currentSelectionResult] != nil;
}

- (nullable MADRefreshTelemetry *)telemetryForResult:(nullable MADDataResult *)result {
	if (result == nil || _document.headlessDocument == nil) return nil;
	return [_document.headlessDocument refreshTelemetryForResult:result];
}

- (void)showRefreshFailureStatusForError:(nullable NSError *)error {
	self.lastRefreshError = error;
	MADDataResult *result = [self currentSelectionResult];
	BOOL hasPrevious = result != nil;
	NSDate *previousDate = hasPrevious ? [self telemetryForResult:result].publishedAt : nil;
	NSString *message = MADViewerIsCancellationError(error)
		? [MADMacViewerViewController cancellationStatusMessageWithPreviousResult:hasPrevious
															  previousRefreshDate:previousDate
																		   locale:self.localizationLocale
																		   bundle:self.localizationBundle]
		: [MADMacViewerViewController failureStatusMessageForError:error
												 hasPreviousResult:hasPrevious
											   previousRefreshDate:previousDate
															locale:self.localizationLocale
															bundle:self.localizationBundle];
	NSString *detail = nil;
	if (!MADViewerIsCancellationError(error)) {
		detail = MADViewerErrorMessage(error, MADViewerLocalizedString(@"Refresh failed.",
			NSLocalizedString(@"Refresh failed.", @"Viewer status line: the refresh failed with no more specific reason."), self.localizationLocale, self.localizationBundle));
	}
	[self setStatusMessage:message color:[NSColor systemRedColor] detail:detail];
	if (!hasPrevious) {
		BOOL cancelled = MADViewerIsCancellationError(error);
		[self showEmptyStateWithIdentifier:(cancelled ? @"cancelled" : @"failed")
									 title:(cancelled
											? NSLocalizedString(@"Refresh cancelled", @"Viewer empty state title when a refresh is cancelled with no prior result.")
											: NSLocalizedString(@"Refresh failed", @"Viewer empty state title when a refresh fails with no prior result."))
								   message:(detail ?: message)
							  allowsRefresh:YES];
	}
}

- (void)locateMissingSQLiteDatabaseWithURL:(NSURL *)url
								completion:(nullable void (^)(BOOL success, NSError * _Nullable error))completion {
	if (url == nil || _document == nil) {
		if (completion) {
			completion(NO, [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorNoDocument userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No SQLite file URL selected.", @"Error: the user must choose a SQLite database file.") }]);
		}
		return;
	}
	MADDatabaseConnectionSqlite3 *newConn = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:url];
	[_document updateDatabaseConnection:newConn credentials:nil saveToKeychain:NO];
	[self performRefreshWithCompletion:^(BOOL success, NSError * _Nullable error) {
		if (completion) completion(success, error);
	} presentAlerts:NO onRetrySuccess:nil];
}

- (void)handleRefreshFailureWithError:(nullable NSError *)error
					   onRetrySuccess:(nullable void (^)(void))onRetrySuccess {
	[self showRefreshFailureStatusForError:error];
	if ([self currentSelectionHasResult]) {
		[self reloadPreview];
	}
	if (MADViewerIsCancellationError(error)) return;
	[self presentRefreshFailureAlertWithError:error onRetrySuccess:onRetrySuccess];
}

- (void)presentRefreshFailureAlertWithError:(nullable NSError *)error
							  onRetrySuccess:(nullable void (^)(void))onRetrySuccess {
	if (MADViewerIsCancellationError(error)) return;
	MADHeadlessDocument *doc = _document.headlessDocument;
	MADDatabaseConnection *conn = doc.database.databaseConnection;
	BOOL isSQLite = (conn.databaseType == MADDatabaseTypeSqlite3);

	NSWindow *win = self.view.window;
	MADMacWindowController *wc = [win.windowController isKindOfClass:[MADMacWindowController class]]
		? (MADMacWindowController *)win.windowController
		: nil;

	// Case 1: SQLite File Not Found
	if (isSQLite && ([error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
					 (error.code == MADDatabaseSqlite3ErrorFileNotFound || error.code == MADDatabaseSqlite3ErrorConnectFailed))) {
		if (win == nil || !win.isVisible) {
			return;
		}
		NSString *expectedPath = error.userInfo[NSFilePathErrorKey];
		if (expectedPath.length == 0 && [conn conformsToProtocol:@protocol(MADDatabaseConnectionsPropertiesURL)]) {
			expectedPath = ((id <MADDatabaseConnectionsPropertiesURL>)conn).databaseUrl.path;
		}
		if (expectedPath.length == 0) {
			expectedPath = _document.rptqDatabase.ownedByUser.host ?: _document.rptqDatabase.ownedByUser.dbname ?: @"database.sqlite3";
		}
		NSString *fileName = expectedPath.lastPathComponent.length > 0 ? expectedPath.lastPathComponent : @"SQLite database";

		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleWarning;
		alert.messageText = [[NSString alloc] initWithFormat:NSLocalizedString(@"Database File “%@” Could Not Be Found", @"Refresh alert title. %@ is the missing SQLite file name."), fileName];
		alert.informativeText = [[NSString alloc] initWithFormat:NSLocalizedString(@"MAD Designer could not find the SQLite database file for this report at:\n%@\n\nWould you like to locate the database file on your Mac?", @"Refresh alert body. %@ is the expected file path. The last sentence asks whether to open a file chooser."), expectedPath];
		[alert addButtonWithTitle:NSLocalizedString(@"Locate File…", @"Refresh alert button that opens a file chooser for the missing database.")];
		[alert addButtonWithTitle:NSLocalizedString(@"Cancel", @"Refresh alert button that dismisses the alert.")];

		__weak typeof(self) weakSelf = self;
		[alert beginSheetModalForWindow:win completionHandler:^(NSModalResponse returnCode) {
			__strong typeof(weakSelf) strongSelf = weakSelf;
			if (strongSelf == nil || returnCode != NSAlertFirstButtonReturn) {
				return;
			}
			NSOpenPanel *panel = [NSOpenPanel openPanel];
			panel.title = [[NSString alloc] initWithFormat:NSLocalizedString(@"Locate “%@”", @"Open panel title when locating a missing database. %@ is the file name."), fileName];
			panel.message = [[NSString alloc] initWithFormat:NSLocalizedString(@"Select the SQLite database file “%@” for this report.", @"Open panel message when locating a missing database. %@ is the file name."), fileName];
			panel.canChooseFiles = YES;
			panel.canChooseDirectories = NO;
			panel.allowsMultipleSelection = NO;
			if (strongSelf.document.fileURL.isFileURL) {
				panel.directoryURL = [strongSelf.document.fileURL URLByDeletingLastPathComponent];
			}
			[panel beginSheetModalForWindow:win completionHandler:^(NSModalResponse panelResp) {
				if (panelResp == NSModalResponseOK && panel.URL != nil) {
					[strongSelf locateMissingSQLiteDatabaseWithURL:panel.URL completion:^(BOOL ok, NSError * _Nullable retryErr) {
						if (ok && onRetrySuccess) {
							onRetrySuccess();
						} else if (!ok && retryErr != nil) {
							[strongSelf handleRefreshFailureWithError:retryErr onRetrySuccess:onRetrySuccess];
						}
					}];
				}
			}];
		}];
		return;
	}

	// Case 2: Server Database Needs Credentials or Authentication Failed
	if ([self isAuthenticationError:error] && (_document.isComposed || !isSQLite)) {
		if (wc != nil && win != nil && win.isVisible) {
			__weak typeof(self) weakSelf = self;
			if (_document.isComposed) {
				// A composition asks for each source that still lacks a credential, one
				// sheet at a time.  The error names the source the server rejected.
				NSString *sourceName = error.userInfo[MADOperationRefreshSourceNameKey];
				[wc promptForSourceCredentialsStartingWithSourceName:sourceName
														  completion:^(BOOL provided) {
					if (provided) [weakSelf performRefreshWithSuccessHandler:onRetrySuccess];
				}];
			} else {
				NSString *prompt = [self formattedMessageForError:error fallback:NSLocalizedString(@"Enter credentials to connect to the database server.", @"Prompt shown when the database server rejected the credentials.")];
				[wc presentConnectionSettingsWithPrompt:prompt onUpdated:^{
					[weakSelf performRefreshWithSuccessHandler:onRetrySuccess];
				}];
			}
		}
		return;
	}

	// Case 3: Server Database Unreachable / Network Error / SQL Error
	if (win != nil && win.isVisible) {
		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleWarning;
		alert.messageText = error.localizedDescription ?: NSLocalizedString(@"Could Not Refresh Report Data", @"Refresh alert title when there is no more specific error message.");
		NSString *reason = error.localizedFailureReason;
		alert.informativeText = (reason.length > 0 && ![reason isEqualToString:alert.messageText])
			? reason
			: NSLocalizedString(@"Check that the database server is reachable and your connection settings are valid.", @"Refresh alert body suggesting the likely causes.");
		[alert addButtonWithTitle:NSLocalizedString(@"Connection Settings…", @"Refresh alert button that opens the database connection settings.")];
		[alert addButtonWithTitle:NSLocalizedString(@"Retry", @"Refresh alert button that tries the refresh again.")];
		[alert addButtonWithTitle:NSLocalizedString(@"Cancel", @"Refresh alert button that dismisses the alert.")];

		__weak typeof(self) weakSelf = self;
		[alert beginSheetModalForWindow:win completionHandler:^(NSModalResponse returnCode) {
			__strong typeof(weakSelf) strongSelf = weakSelf;
			if (strongSelf == nil) return;
			if (returnCode == NSAlertFirstButtonReturn && wc != nil) {
				NSString *prompt = [strongSelf formattedMessageForError:error fallback:nil];
				[wc presentConnectionSettingsWithPrompt:prompt onUpdated:^{
					[strongSelf performRefreshWithSuccessHandler:onRetrySuccess];
				}];
			} else if (returnCode == NSAlertSecondButtonReturn) {
				[strongSelf performRefreshWithSuccessHandler:onRetrySuccess];
			}
		}];
	}
}

- (void)performRefreshWithCompletion:(nullable void (^)(BOOL success, NSError * _Nullable error))completion
					  presentAlerts:(BOOL)presentAlerts
					onRetrySuccess:(nullable void (^)(void))onRetrySuccess {
	MADMacDocument *document = _document;
	MADHeadlessDocument *doc = document.headlessDocument;
	// A refresh supersedes any in-flight verified export verification.
	[self.activeVerifiedExportCancellation cancel];
	self.activeVerifiedExportCancellation = nil;
	if (doc == nil) {
		if (completion) {
			completion(NO, [NSError errorWithDomain:MADMacViewerErrorDomain
												code:MADMacViewerErrorNoDocument
											userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No document is open.", @"Error: an action needs an open report.") }]);
		}
		return;
	}

	self.refreshGeneration += 1;
	NSUInteger generation = self.refreshGeneration;
	self.activeRefreshGeneration = generation;
	NSUInteger expectedDocumentGeneration = document.refreshGeneration + 1;
	self.activeDocumentRefreshGeneration = expectedDocumentGeneration;

	_renderedPaperType = _selectedPaperType ?: MTPaperTypeLetter;
	[doc setPaperType:_renderedPaperType];
	_renderedPaperSize = doc.paperSize;
	MADLogInfo("refresh action generation=%lu", (unsigned long)generation);
	[self updateExportButtonAvailability];
	if (_printButton != nil) _printButton.enabled = NO;
	[_spinner startAnimation:nil];
	[self setStatusMessage:NSLocalizedString(@"Executing SQL query and formatting report pages…", @"Viewer status line while refresh and rendering are running.")
					 color:[NSColor secondaryLabelColor]];
	if (![self currentSelectionHasResult]) {
		[self showEmptyStateWithIdentifier:@"refreshing"
									 title:NSLocalizedString(@"Refreshing report…", @"Viewer empty state title while a refresh runs with no prior result.")
								   message:NSLocalizedString(@"Running the query and rendering the report pages.", @"Viewer empty state explanation while a refresh runs with no prior result.")
							  allowsRefresh:NO];
	}

	__weak typeof(self) weakSelf = self;
	[document refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable error) {
		__strong typeof(weakSelf) strongSelf = weakSelf;
		if (!strongSelf) return;
		if (strongSelf.document != document || strongSelf.refreshGeneration != generation) {
			return;
		}
		if (document.refreshGeneration != expectedDocumentGeneration) {
			// The document replaced its headless document or closed while this
			// refresh was running: release the Viewer's active state and deliver
			// the stale completion instead of leaving the spinner/generation stuck.
			strongSelf.activeRefreshGeneration = 0;
			strongSelf.activeDocumentRefreshGeneration = 0;
			[strongSelf.spinner stopAnimation:nil];
			[strongSelf updateExportButtonAvailability];
			if (completion) completion(NO, error);
			return;
		}
		strongSelf.activeRefreshGeneration = 0;
		strongSelf.activeDocumentRefreshGeneration = 0;
		if (expectedDocumentGeneration > strongSelf.lastDocumentRefreshGeneration) {
			strongSelf.lastDocumentRefreshGeneration = expectedDocumentGeneration;
		}
		[strongSelf.spinner stopAnimation:nil];
		if (!success) {
			strongSelf.lastRefreshError = error;
			if ([strongSelf currentSelectionHasResult]) {
				[strongSelf reloadPreview];
			} else {
				[strongSelf showRefreshFailureStatusForError:error];
				[strongSelf updateExportButtonAvailability];
			}
			if (presentAlerts) {
				[strongSelf presentRefreshFailureAlertWithError:error onRetrySuccess:onRetrySuccess];
			}
			if (completion) completion(NO, error);
			return;
		}
		strongSelf.lastRefreshError = nil;
		[strongSelf reloadPreview];
		// The first-run "press Refresh" hint no longer applies once a refresh
		// has succeeded and rendered; Help > Show Tips Again re-enables it.
		if (strongSelf.tipBar != nil && !strongSelf.tipBar.isDismissed) {
			[strongSelf.tipBar dismissTip:nil];
		}
		if (completion) completion(YES, nil);
	}];
}

- (void)performRefreshWithSuccessHandler:(nullable void (^)(void))onSuccess {
	[self performRefreshWithCompletion:^(BOOL success, NSError * _Nullable __unused error) {
		if (success && onSuccess) onSuccess();
	} presentAlerts:YES onRetrySuccess:onSuccess];
}

- (void)refreshReportAction:(id) __unused sender {
	[self performRefreshWithSuccessHandler:nil];
}

- (BOOL)isShowingRowGrid {
	return _rowGridScrollView != nil && !_rowGridScrollView.hidden;
}

- (NSString *)selectedNodeName {
	RptqQuery *query = _document.selectedQuery;
	return query.name.length > 0
		? query.name
		: NSLocalizedString(@"Query", @"Default query name in the selector.");
}

/// YES when the selected node's own ordered bands carry at least one element.
- (BOOL)selectedNodeHasElements {
	for (RptqDocumentSection *section in [_document orderedSections]) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			if (row.hasObjects.count > 0) return YES;
		}
	}
	return NO;
}

/// Clears the PDF and the row grid so a previous node's content never flashes.
- (void)clearPreviewContent {
	[self hideEmptyState];
	if (_pdfView != nil) _pdfView.document = nil;
	if (_rowGridScrollView != nil) _rowGridScrollView.hidden = YES;
	// Until something renders, paging, zoom, and paper controls have nothing to act on.
	if (_pageControlsStack != nil) _pageControlsStack.hidden = YES;
	_gridRows = @[];
	[_rowGridView reloadData];
	if (_printButton != nil) _printButton.enabled = NO;
}

- (nullable NSError *)showRowGridForResult:(MADDataResult *)result {
	MADDataTableFast *table = result.dataTable;
	NSArray<NSString *> *keys = result.columnKeys ?: @[];
	NSMutableArray<NSDictionary<NSString *, id> *> *rows =
		[[NSMutableArray alloc] initWithCapacity:result.numberOfRows];
	for (NSUInteger i = 0; i < result.numberOfRows; i++) {
		NSError *error = nil;
		NSDictionary *row = [table dataForRow:i + 1 error:&error];
		if (row == nil) {
			return error ?: [NSError errorWithDomain:MADReportRenderErrorDomain
												 code:MADReportRenderErrorAggregateQueryFailed
											 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"Could not render the report.", @"Viewer status line when the PDF preview failed.") }];
		}
		[rows addObject:row];
	}

	while (_rowGridView.numberOfColumns > 0) {
		[_rowGridView removeTableColumn:_rowGridView.tableColumns.lastObject];
	}
	NSMutableSet<NSString *> *usedTitles = [NSMutableSet setWithCapacity:keys.count];
	NSUInteger index = 0;
	for (NSString *key in keys) {
		// The logical field key is the readable column name (an output key for a composed
		// node, "<alias>.<field>" for a leaf); the column's SQL expression is not.
		// A leaf's key reaches here quoted for SQLite ("Artist0"."ArtistId"); show the
		// field name, keeping the qualified form only when two columns would collide.
		NSString *title = key;
		if (title.length == 0) {
			title = [NSString localizedStringWithFormat:
				NSLocalizedString(@"Column %lu", @"Fallback row-grid column header when the result carries no column name. %lu is the column number."),
				(unsigned long)(index + 1)];
		}
		NSString *unquoted = [title stringByReplacingOccurrencesOfString:@"\"" withString:@""];
		NSArray<NSString *> *qualified = [unquoted componentsSeparatedByString:@"."];
		NSString *shortTitle = qualified.count > 1 ? qualified.lastObject : unquoted;
		NSString *displayTitle = [usedTitles containsObject:shortTitle] ? unquoted : shortTitle;
		[usedTitles addObject:displayTitle];
		NSTableColumn *tableColumn = [[NSTableColumn alloc] initWithIdentifier:key];
		tableColumn.title = displayTitle;
		tableColumn.width = 120.0;
		tableColumn.minWidth = 60.0;
		[_rowGridView addTableColumn:tableColumn];
		index++;
	}
	_gridRows = rows;
	[_rowGridView reloadData];

	_rowGridScrollView.hidden = NO;
	_pdfView.hidden = YES;
	_printButton.enabled = NO;
	// Rows have no pages, zoom, or paper: hide those controls rather than leaving them dead.
	_pageControlsStack.hidden = YES;
	return nil;
}

- (void)reloadPreview {
	MADHeadlessDocument *doc = _document.headlessDocument;
	[self clearPreviewContent];
	self.displayedResult = nil;
	self.displayedNodeName = nil;
	self.displayedTelemetry = nil;
	self.displayedReportRows = 0;
	self.displayedPageCount = 0;
	self.displayedPagesKnown = NO;
	self.displayedUsesRowGrid = NO;
	if (doc == nil) {
		[self setStatusMessage:NSLocalizedString(@"Not yet refreshed. Click “Refresh” to query the database and render the report.", @"Viewer status line before the first refresh. The quoted word matches the Refresh button.")
						 color:[NSColor secondaryLabelColor]];
		[self showEmptyStateWithIdentifier:@"no-document"
									 title:NSLocalizedString(@"No report open", @"Viewer empty state title when no report document is open.")
								   message:NSLocalizedString(@"Open or create a report, then refresh it to view its pages here.", @"Viewer empty state explanation when no report document is open.")
							  allowsRefresh:NO];
		[self updateZoomAndPageControls];
		[self updateExportButtonAvailability];
		return;
	}

	BOOL isReportRoot = [_document queryIsReportRoot:_document.selectedQuery];
	MADDataResult *result = [_document resultForQuery:_document.selectedQuery];
	if (result == nil) {
		if (self.lastRefreshError != nil) {
			[self showRefreshFailureStatusForError:self.lastRefreshError];
		} else if (self.activeRefreshGeneration != 0) {
			[self setStatusMessage:NSLocalizedString(@"Executing SQL query and formatting report pages…", @"Viewer status line while refresh and rendering are running.")
							 color:[NSColor secondaryLabelColor]];
			[self showEmptyStateWithIdentifier:@"refreshing"
										 title:NSLocalizedString(@"Refreshing report…", @"Viewer empty state title while a refresh runs with no prior result.")
									   message:NSLocalizedString(@"Running the query and rendering the report pages.", @"Viewer empty state explanation while a refresh runs with no prior result.")
								  allowsRefresh:NO];
		} else if (!doc.refreshed && isReportRoot) {
			[self setStatusMessage:NSLocalizedString(@"Not yet refreshed. Click “Refresh” to query the database and render the report.", @"Viewer status line before the first refresh. The quoted word matches the Refresh button.")
							 color:[NSColor secondaryLabelColor]];
			[self showEmptyStateWithIdentifier:@"no-result"
										 title:NSLocalizedString(@"No result yet", @"Viewer empty state title before the first refresh.")
									   message:NSLocalizedString(@"Refresh the report to run its query and render the result you will review and export.", @"Viewer empty state explanation before the first refresh.")
								  allowsRefresh:YES];
		} else {
			[self setStatusMessage:[NSString localizedStringWithFormat:
				NSLocalizedString(@"“%@” has no data yet. Click “Refresh” to load the composition.", @"Viewer status line before the first refresh while a source is selected. %@ is the source's name."),
				[self selectedNodeName]]
							 color:[NSColor secondaryLabelColor]];
			[self showEmptyStateWithIdentifier:@"source-no-result"
										 title:NSLocalizedString(@"No result for this source", @"Viewer empty state title when a selected composition source has not been refreshed.")
									   message:NSLocalizedString(@"Refresh the report to load this source's data.", @"Viewer empty state explanation for an unrefreshed composition source.")
								  allowsRefresh:YES];
		}
		[self updateZoomAndPageControls];
		[self updateExportButtonAvailability];
		return;
	}

	[doc setPaperType:_renderedPaperType];
	_renderedPaperSize = doc.paperSize;

	MADRefreshTelemetry *telemetry = [self telemetryForResult:result];
	NSDate *refreshDate = telemetry.publishedAt;
	NSError *currentError = nil;
	BOOL resultCurrent = NO;
	if ([_document isRefreshInFlight]) {
		resultCurrent = [_document isResultCurrentForQuery:_document.selectedQuery error:&currentError];
	} else {
		resultCurrent = [_document isReviewedResult:result currentForQuery:_document.selectedQuery error:&currentError];
	}
	BOOL verificationFailed = (!resultCurrent && currentError != nil &&
		[currentError.domain isEqualToString:@"MADMacDocument"] && currentError.code == 24);
	BOOL isFresh = (doc.refreshed && self.lastRefreshError == nil && resultCurrent);
	NSUInteger rowCount = result.numberOfRows;
	self.displayedResult = result;
	self.displayedNodeName = [self selectedNodeName];
	self.displayedTelemetry = telemetry;
	self.displayedReportRows = rowCount;

	if (![self selectedNodeHasElements]) {
		// A node with no layout is a report of rows, not an error.
		NSError *gridError = [self showRowGridForResult:result];
		if (gridError != nil) {
			self.displayedPagesKnown = NO;
			NSString *message = NSLocalizedString(@"Could not render the report.", @"Viewer status line when the PDF preview failed.");
			NSString *detail = [self formattedMessageForError:gridError fallback:message];
			[self setStatusMessage:message color:[NSColor systemRedColor] detail:detail];
			[self showEmptyStateWithIdentifier:@"render-failed"
										 title:message
									   message:detail ?: NSLocalizedString(@"Refresh the report to try rendering again.", @"Fallback viewer empty state explanation when rendering fails.")
								  allowsRefresh:YES];
			[self updateZoomAndPageControls];
			[self updateExportButtonAvailability];
			return;
		}
		self.displayedUsesRowGrid = YES;
		self.displayedPagesKnown = YES;
		NSString *message;
		NSColor *color;
		NSString *detail = nil;
		if (self.lastRefreshError != nil) {
			message = MADViewerIsCancellationError(self.lastRefreshError)
				? [MADMacViewerViewController cancellationStatusMessageWithPreviousResult:YES previousRefreshDate:refreshDate locale:self.localizationLocale bundle:self.localizationBundle]
				: [MADMacViewerViewController failureStatusMessageForError:self.lastRefreshError hasPreviousResult:YES previousRefreshDate:refreshDate locale:self.localizationLocale bundle:self.localizationBundle];
			color = [NSColor systemRedColor];
			if (!MADViewerIsCancellationError(self.lastRefreshError)) {
				detail = MADViewerErrorMessage(self.lastRefreshError, MADViewerLocalizedString(@"Refresh failed.",
					NSLocalizedString(@"Refresh failed.", @"Viewer status line: the refresh failed with no more specific reason."), self.localizationLocale, self.localizationBundle));
			}
		} else if (verificationFailed) {
			message = [MADMacViewerViewController gridVerificationFailureStatusMessageForRowCount:rowCount
																				  refreshDate:refreshDate
																					   locale:self.localizationLocale
																					   bundle:self.localizationBundle];
			color = [NSColor systemOrangeColor];
			detail = MADViewerErrorMessage(currentError, MADViewerLocalizedString(@"Verification failed.",
				NSLocalizedString(@"Verification failed.", @"Viewer status detail when a saved result cannot be verified."), self.localizationLocale, self.localizationBundle));
		} else {
			message = [MADMacViewerViewController gridStatusMessageForRowCount:rowCount
															   isFreshRefresh:isFresh
																 refreshDate:refreshDate
																	  locale:self.localizationLocale
																	  bundle:self.localizationBundle];
			color = isFresh ? [NSColor systemGreenColor] : [NSColor secondaryLabelColor];
		}
		[self setStatusMessage:message color:color detail:detail];
		[self updateZoomAndPageControls];
		[self updateExportButtonAvailability];
		return;
	}

	// Render the selected node's PDF into a temporary file using the locked paper type.
	NSURL *tmpPDFURL = [MADURLFactory newURLForTemporaryFileWithPurpose:@"preview"
															 identifier:NSUUID.UUID.UUIDString
														  pathExtension:@"pdf"];
	NSError *pdfErr = nil;
	BOOL exported = [self exportCurrentNodeInFormat:@"pdf" toURL:tmpPDFURL error:&pdfErr];
	if (exported) {
		PDFDocument *pdfDoc = [[PDFDocument alloc] initWithURL:tmpPDFURL];
		if (pdfDoc == nil) {
			exported = NO;
			pdfErr = [NSError errorWithDomain:MADReportRenderErrorDomain
										 code:MADReportRenderErrorPageBuildFailed
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"Could not render the report.", @"Viewer status line when the PDF preview failed.") }];
		} else {
			_pdfView.autoScales = NO;
			_pdfView.document = pdfDoc;
			_pdfView.scaleFactor = _zoomScale;
			_pdfView.hidden = NO;
			_rowGridScrollView.hidden = YES;
			_pageControlsStack.hidden = NO;
			_printButton.enabled = pdfDoc.pageCount > 0;
		}
	}
	if (tmpPDFURL != nil) MADFileSystemRemoveItemAtPath(tmpPDFURL.path, NULL);

	if (!exported) {
		self.displayedPagesKnown = NO;
		NSString *message = NSLocalizedString(@"Could not render the report.", @"Viewer status line when the PDF preview failed.");
		NSString *detail = pdfErr != nil ? [self formattedMessageForError:pdfErr fallback:message] : nil;
		[self setStatusMessage:message color:[NSColor systemRedColor] detail:detail];
		[self showEmptyStateWithIdentifier:@"render-failed"
									 title:message
								   message:detail ?: NSLocalizedString(@"Refresh the report to try rendering again.", @"Fallback viewer empty state explanation when rendering fails.")
							  allowsRefresh:YES];
		[self updateZoomAndPageControls];
		[self updateExportButtonAvailability];
		return;
	}

	NSUInteger pageCount = _pdfView.document ? _pdfView.document.pageCount : 0;
	self.displayedPageCount = pageCount;
	self.displayedPagesKnown = YES;
	if (pageCount == 0 && self.lastRefreshError == nil && !verificationFailed) {
		if (rowCount == 0) {
			[self showEmptyStateWithIdentifier:@"zero-rows"
										 title:NSLocalizedString(@"No rows found", @"Viewer empty state title when a report succeeded with zero rows and rendered no pages.")
									   message:NSLocalizedString(@"The report ran successfully, but its query returned no rows. Adjust the query or refresh again after the data changes.", @"Viewer empty state explanation for a successful zero-row result.")
								  allowsRefresh:YES];
		} else {
			[self showEmptyStateWithIdentifier:@"no-pages"
										 title:NSLocalizedString(@"No pages were produced", @"Viewer empty state title when a result with rows rendered zero pages.")
									   message:NSLocalizedString(@"Refresh the report to render its pages again.", @"Viewer empty state explanation when a result produced no pages.")
								  allowsRefresh:YES];
		}
	}
	NSString *message;
	NSColor *color;
	NSString *detail = nil;
	if (self.lastRefreshError != nil) {
		message = MADViewerIsCancellationError(self.lastRefreshError)
			? [MADMacViewerViewController cancellationStatusMessageWithPreviousResult:YES previousRefreshDate:refreshDate locale:self.localizationLocale bundle:self.localizationBundle]
			: [MADMacViewerViewController failureStatusMessageForError:self.lastRefreshError hasPreviousResult:YES previousRefreshDate:refreshDate locale:self.localizationLocale bundle:self.localizationBundle];
		color = [NSColor systemRedColor];
		if (!MADViewerIsCancellationError(self.lastRefreshError)) {
			detail = MADViewerErrorMessage(self.lastRefreshError, MADViewerLocalizedString(@"Refresh failed.",
				NSLocalizedString(@"Refresh failed.", @"Viewer status line: the refresh failed with no more specific reason."), self.localizationLocale, self.localizationBundle));
		}
	} else if (verificationFailed) {
		message = [MADMacViewerViewController verificationFailureStatusMessageForPageCount:pageCount
																				 rowCount:rowCount
																			  refreshDate:refreshDate
																				   locale:self.localizationLocale
																				   bundle:self.localizationBundle];
		color = [NSColor systemOrangeColor];
		detail = MADViewerErrorMessage(currentError, MADViewerLocalizedString(@"Verification failed.",
			NSLocalizedString(@"Verification failed.", @"Viewer status detail when a saved result cannot be verified."), self.localizationLocale, self.localizationBundle));
	} else {
		message = [MADMacViewerViewController statusMessageForPageCount:pageCount
															 rowCount:rowCount
														isFreshRefresh:isFresh
														  refreshDate:refreshDate
															   locale:self.localizationLocale
															   bundle:self.localizationBundle];
		color = isFresh ? [NSColor systemGreenColor] : [NSColor secondaryLabelColor];
	}
	[self setStatusMessage:message color:color detail:detail];
	[self updateZoomAndPageControls];
	[self updateExportButtonAvailability];
}

- (MADMacRefreshDetails *)currentRefreshDetails {
	MADDataResult *result = [self currentSelectionResult];
	if (result == nil) return nil;
	MADRefreshTelemetry *telemetry = [self telemetryForResult:result];
	BOOL matches = (self.displayedResult == result);
	BOOL rowGrid = matches ? self.displayedUsesRowGrid : ![self selectedNodeHasElements];
	BOOL pagesKnown = matches ? self.displayedPagesKnown : NO;
	NSUInteger pageCount = matches ? self.displayedPageCount : 0;
	return [MADMacViewerViewController refreshDetailsForResult:result
													 telemetry:telemetry
													  nodeName:[self selectedNodeName]
													 pageCount:pageCount
													pagesKnown:pagesKnown
													   rowGrid:rowGrid
														locale:self.localizationLocale
														bundle:self.localizationBundle
													  timeZone:nil];
}

- (NSDictionary<NSString *, id> *)currentRefreshDetailsDictionary {
	return [[self currentRefreshDetails] dictionaryRepresentation] ?: @{};
}

- (nullable NSViewController *)makeRefreshDetailsController {
	MADMacRefreshDetails *details = [self currentRefreshDetails];
	if (details == nil) return nil;
	return [[MADMacRefreshDetailsViewController alloc] initWithDetails:details];
}

+ (MADMacRefreshDetails *)refreshDetailsForResult:(nullable MADDataResult *)result
										telemetry:(nullable MADRefreshTelemetry *)telemetry
										 nodeName:(NSString *)nodeName
										pageCount:(NSUInteger)pageCount
									   pagesKnown:(BOOL)pagesKnown
										  rowGrid:(BOOL)rowGrid
										   locale:(nullable NSLocale *)locale
										   bundle:(nullable NSBundle *)bundle
										 timeZone:(nullable NSTimeZone *)timeZone {
	NSLocale *effective = MADViewerEffectiveLocale(locale);
	MADMacRefreshDetails *details = [[MADMacRefreshDetails alloc] init];
	details.title = MADViewerLocalizedString(@"Refresh Details",
		NSLocalizedString(@"Refresh Details", @"Title of the refresh details sheet."), locale, bundle);
	if (telemetry == nil) {
		details.unavailableMessage = MADViewerLocalizedString(@"Refresh details are unavailable for this result. Refresh the report to record them.",
			NSLocalizedString(@"Refresh details are unavailable for this result. Refresh the report to record them.", @"Refresh details message when no verified telemetry exists for the result."), locale, bundle);
	}
	NSMutableArray<MADMacRefreshDetailRow *> *rows = [NSMutableArray array];
	void (^addRow)(NSString *, NSString *, NSString *, NSString *) = ^(NSString *identifier, NSString *label, NSString *value, NSString *note) {
		MADMacRefreshDetailRow *row = [[MADMacRefreshDetailRow alloc] init];
		row.identifier = identifier;
		row.label = label;
		row.value = value ?: @"";
		row.note = note;
		[rows addObject:row];
	};
	NSString *unavailable = MADViewerLocalizedString(@"Unavailable",
		NSLocalizedString(@"Unavailable", @"Value shown when a refresh detail is not available."), locale, bundle);

	NSString *verifiedTime = telemetry.publishedAt != nil
		? MADViewerFormattedRefreshDate(telemetry.publishedAt, effective, timeZone)
		: unavailable;
	addRow(@"verifiedRefreshTime",
		   MADViewerLocalizedString(@"Verified refresh time",
			   NSLocalizedString(@"Verified refresh time", @"Refresh details row label for the verified publication time."), locale, bundle),
		   verifiedTime, nil);

	NSString *scope = unavailable;
	if (telemetry != nil) {
		scope = telemetry.fullRefresh
			? MADViewerLocalizedString(@"Full refresh (all sources)",
				NSLocalizedString(@"Full refresh (all sources)", @"Refresh details value for a full document refresh."), locale, bundle)
			: MADViewerLocalizedString(@"Selected report only",
				NSLocalizedString(@"Selected report only", @"Refresh details value for a selected-report refresh."), locale, bundle);
	}
	addRow(@"refreshScope",
		   MADViewerLocalizedString(@"Refresh scope",
			   NSLocalizedString(@"Refresh scope", @"Refresh details row label for the refresh scope."), locale, bundle),
		   scope, nil);

	addRow(@"selectedReport",
		   MADViewerLocalizedString(@"Selected report",
			   NSLocalizedString(@"Selected report", @"Refresh details row label for the selected report name."), locale, bundle),
		   nodeName ?: @"", nil);

	NSString *liveValue = telemetry != nil
		? MADViewerGroupedNumber((unsigned long long)telemetry.liveDatabasesQueried, effective)
		: unavailable;
	addRow(@"liveDatabases",
		   MADViewerLocalizedString(@"Live databases queried",
			   NSLocalizedString(@"Live databases queried", @"Refresh details row label for distinct live databases."), locale, bundle),
		   liveValue,
		   MADViewerLocalizedString(@"Distinct external database identities queried successfully for data. Multiple roles or queries on one database count once; different databases on one server count separately.",
			   NSLocalizedString(@"Distinct external database identities queried successfully for data. Multiple roles or queries on one database count once; different databases on one server count separately.", @"Refresh details explanation of the live database count."), locale, bundle));
	if (telemetry != nil) {
		addRow(@"networkDatabases",
			   MADViewerLocalizedString(@"Network databases",
				   NSLocalizedString(@"Network databases", @"Refresh details row label for network databases queried."), locale, bundle),
			   MADViewerGroupedNumber((unsigned long long)telemetry.networkDatabasesQueried, effective), nil);
		addRow(@"sqliteFiles",
			   MADViewerLocalizedString(@"SQLite files",
				   NSLocalizedString(@"SQLite files", @"Refresh details row label for external SQLite files queried."), locale, bundle),
			   MADViewerGroupedNumber((unsigned long long)telemetry.sqliteFilesQueried, effective), nil);
		NSUInteger index = 0;
		for (MADRefreshDatabaseIdentity *identity in telemetry.databasesQueried) {
			index += 1;
			NSString *labelFormat = MADViewerLocalizedString(@"Database %lu",
				NSLocalizedString(@"Database %lu", @"Refresh details identity row label. %lu is the 1-based identity number."), locale, bundle);
			NSString *label = [[NSString alloc] initWithFormat:labelFormat locale:effective, (unsigned long)index];
			NSString *summary = identity.summary.length > 0 ? identity.summary : (identity.canonicalKey ?: @"");
			NSString *kind = identity.kind == MADRefreshDatabaseKindSQLiteFile
				? MADViewerLocalizedString(@"SQLite file",
					NSLocalizedString(@"SQLite file", @"Refresh details note for an external SQLite file identity."), locale, bundle)
				: MADViewerLocalizedString(@"Network database",
					NSLocalizedString(@"Network database", @"Refresh details note for a network database identity."), locale, bundle);
			addRow([NSString stringWithFormat:@"database.%lu", (unsigned long)index], label, summary, kind);
		}
	}

	NSString *rowsReceivedValue = telemetry != nil
		? MADViewerGroupedNumber(telemetry.rowsReceived, effective)
		: unavailable;
	addRow(@"rowsReceived",
		   MADViewerLocalizedString(@"Rows received",
			   NSLocalizedString(@"Rows received", @"Refresh details row label for rows received from source fetches."), locale, bundle),
		   rowsReceivedValue,
		   MADViewerLocalizedString(@"From source fetches, before local joins and filters.",
			   NSLocalizedString(@"From source fetches, before local joins and filters.", @"Refresh details note explaining the scope of rows received."), locale, bundle));

	NSString *reportRowsValue = result != nil
		? MADViewerGroupedNumber((unsigned long long)result.numberOfRows, effective)
		: unavailable;
	addRow(@"reportRows",
		   MADViewerLocalizedString(@"Report rows",
			   NSLocalizedString(@"Report rows", @"Refresh details row label for the selected report's logical result rows."), locale, bundle),
		   reportRowsValue,
		   MADViewerLocalizedString(@"Logical result rows before pagination; group headers and footers are not counted.",
			   NSLocalizedString(@"Logical result rows before pagination; group headers and footers are not counted.", @"Refresh details note explaining report row scope."), locale, bundle));

	NSString *pagesValue = unavailable;
	if (rowGrid) {
		pagesValue = MADViewerLocalizedString(@"Not rendered (no report layout)",
			NSLocalizedString(@"Not rendered (no report layout)", @"Refresh details value when the report has no layout and is shown as a row grid."), locale, bundle);
	} else if (pagesKnown) {
		pagesValue = MADViewerGroupedNumber((unsigned long long)pageCount, effective);
	}
	addRow(@"pagesRendered",
		   MADViewerLocalizedString(@"Pages rendered",
			   NSLocalizedString(@"Pages rendered", @"Refresh details row label for the rendered PDF page count."), locale, bundle),
		   pagesValue,
		   MADViewerLocalizedString(@"Actual rendered PDF pages.",
			   NSLocalizedString(@"Actual rendered PDF pages.", @"Refresh details note explaining rendered pages."), locale, bundle));

	if (telemetry != nil && telemetry.timingAvailable) {
		addRow(@"sourceExecutionTime",
			   MADViewerLocalizedString(@"Source execution time",
				   NSLocalizedString(@"Source execution time", @"Refresh details row label for source execution time."), locale, bundle),
			   MADViewerFormattedDuration(telemetry.sourceExecutionSeconds, effective),
			   MADViewerLocalizedString(@"Time spent executing source queries, excluding connection setup.",
				   NSLocalizedString(@"Time spent executing source queries, excluding connection setup.", @"Refresh details note explaining source execution time."), locale, bundle));
		addRow(@"localCompositionTime",
			   MADViewerLocalizedString(@"Local composition time",
				   NSLocalizedString(@"Local composition time", @"Refresh details row label for local composition time."), locale, bundle),
			   MADViewerFormattedDuration(telemetry.localCompositionSeconds, effective),
			   MADViewerLocalizedString(@"Time spent joining, filtering, and aggregating rows locally.",
				   NSLocalizedString(@"Time spent joining, filtering, and aggregating rows locally.", @"Refresh details note explaining local composition time."), locale, bundle));
		addRow(@"totalRefreshTime",
			   MADViewerLocalizedString(@"Total refresh time",
				   NSLocalizedString(@"Total refresh time", @"Refresh details row label for total refresh time."), locale, bundle),
			   MADViewerFormattedDuration(telemetry.totalRefreshSeconds, effective),
			   MADViewerLocalizedString(@"Elapsed time for the refresh.",
				   NSLocalizedString(@"Elapsed time for the refresh.", @"Refresh details note explaining total refresh time."), locale, bundle));
	} else {
		addRow(@"timings",
			   MADViewerLocalizedString(@"Timings",
				   NSLocalizedString(@"Timings", @"Refresh details row label when timings are unavailable."), locale, bundle),
			   unavailable,
			   MADViewerLocalizedString(@"Timing information is unavailable for this result.",
				   NSLocalizedString(@"Timing information is unavailable for this result.", @"Refresh details note when timing information is unavailable."), locale, bundle));
	}
	details.rows = rows;
	return details;
}

+ (NSDictionary<NSString *, id> *)refreshDetailsDictionaryForResult:(nullable MADDataResult *)result
														   telemetry:(nullable MADRefreshTelemetry *)telemetry
															nodeName:(NSString *)nodeName
														   pageCount:(NSUInteger)pageCount
														  pagesKnown:(BOOL)pagesKnown
															 rowGrid:(BOOL)rowGrid
															  locale:(nullable NSLocale *)locale
															  bundle:(nullable NSBundle *)bundle
															timeZone:(nullable NSTimeZone *)timeZone {
	MADMacRefreshDetails *details = [self refreshDetailsForResult:result
														 telemetry:telemetry
														  nodeName:nodeName
														 pageCount:pageCount
														pagesKnown:pagesKnown
														   rowGrid:rowGrid
															locale:locale
															bundle:bundle
														  timeZone:timeZone];
	return [details dictionaryRepresentation];
}

/// Exports `query`'s result through the registry.  The no-query form is the report
/// root's only; a non-root node never falls back to it (that would silently write
/// the root's rows).  The caller has already verified the reviewed result identity.
/// When an engine-owned verified delivery is provisioned the same exporter and
/// writer consume the verified export source; failures refuse and never fall back
/// to an ordinary document lookup.
- (BOOL)exportQuery:(nullable RptqQuery *)query
			 format:(NSString *)formatName
			  toURL:(NSURL *)url
			  error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *doc = _document.headlessDocument;
	if (doc == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorNoDocument userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"No active document to export.", @"Error: an export was requested with no open report.") }];
		}
		return NO;
	}
	RptqQuery *exportQuery = query ?: _document.selectedQuery;
	NSError *verifiedStateError = nil;
	if (![_document resolveVerifiedDeliveryIfProvisionedWithError:&verifiedStateError]) {
		if (error != NULL) *error = verifiedStateError;
		return NO;
	}
	if ([_document isVerifiedDeliveryProvisioned]) {
		if ([_document verifiedDelivery] == nil) {
			if (error != NULL) {
				*error = verifiedStateError ?: [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
						@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") }];
			}
			return NO;
		}
		NSError *captureError = nil;
		MADMacReviewedExport *review = [_document captureReviewedExportForQuery:exportQuery
																		 owner:self
																	 paperType:self.renderedPaperType
																		 error:&captureError];
		if (review == nil) {
			if (error != NULL) *error = captureError ?: [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") }];
			return NO;
		}
		if (review.selectionKind != MADMacReviewedExportSelectionKindVerified) {
			if (error != NULL) *error = [NSError errorWithDomain:@"MADMacDocument" code:22 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed."),
				MADMacReviewedExportReasonErrorKey: @"selection_kind_changed" }];
			return NO;
		}
		return [_document exportVerifiedReviewSynchronously:review format:formatName toURL:url error:error];
	}
	return [self exportOrdinaryQuery:exportQuery format:formatName toURL:url error:error];
}

- (BOOL)exportOrdinaryQuery:(nullable RptqQuery *)query
					 format:(NSString *)formatName
					  toURL:(NSURL *)url
					  error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *doc = _document.headlessDocument;
	if (doc == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorNoDocument userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"No active document to export.", @"Error: an export was requested with no open report.") }];
		}
		return NO;
	}
	RptqQuery *exportQuery = query ?: _document.selectedQuery;
	Class<MADReportExporting> cls = [MADReportExporterRegistry exporterClassForFormat:formatName];
	if (cls == Nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorUnknownFormat userInfo:@{
				NSLocalizedDescriptionKey: [[NSString alloc] initWithFormat:
					NSLocalizedString(@"Unknown export format '%@'.", @"Error: the export format identifier is not registered. %@ is the identifier."), formatName],
				MADMacReviewedExportReasonErrorKey: @"unknown_format" }];
		}
		return NO;
	}
	BOOL isReportRoot = [_document queryIsReportRoot:exportQuery];
	Class exporterClass = (Class)cls;
	id<MADReportExporting> exporter = [[exporterClass alloc] init];
	if ([exporter respondsToSelector:@selector(exportDocument:query:toURL:options:error:)]) {
		return [exporter exportDocument:doc
								  query:exportQuery
								  toURL:url
								options:MADReportExportOptionsNone
								  error:error];
	}
	if (isReportRoot) {
		return [exporter exportDocument:doc toURL:url options:MADReportExportOptionsNone error:error];
	}
	if (error != NULL) {
		*error = [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorNodeUnsupported userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"This format cannot export a specific node.", @"Error when a node-scoped export format does not support selecting the node."),
			MADMacReviewedExportReasonErrorKey: @"node_unsupported" }];
	}
	return NO;
}

/// Exports the selected node for a synchronous preview.  The preview always follows
/// the current selection; the save panel captures its reviewed selection separately.
- (BOOL)exportCurrentNodeInFormat:(NSString *)formatName
							toURL:(NSURL *)url
							error:(NSError * _Nullable __autoreleasing *)error {
	/// Preview rendering draws the selected node's existing result even when its
	/// reviewed export identity is unavailable or stale (offline/reopened cache,
	/// edited definition).  Actual exports still pass the reviewed-identity check.
	RptqQuery *query = _document.selectedQuery;
	return [self exportQuery:query format:formatName toURL:url error:error];
}

/// Identity checks before any export side effect: destination, document and paper
/// identity, reviewed result freshness and the format name.  Returns nil when the
/// captured snapshot may be exported.  Order and errors match the save-panel
/// completion contract.
- (nullable NSError *)reviewedExportRefusalForDocument:(nullable MADMacDocument *)reviewedDocument
                                     headlessDocument:(nullable MADHeadlessDocument *)reviewedHeadlessDocument
                                                query:(nullable RptqQuery *)reviewedQuery
                                       reviewedResult:(nullable MADDataResult *)reviewedResult
                                            paperType:(MTPaperType)reviewedPaperType
                                               format:(nullable NSString *)formatName
                                                toURL:(nullable NSURL *)url {
	if (url == nil) {
		return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorNoDestination userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"No destination was chosen for the export.", @"Export refusal when no destination URL was supplied."),
			MADMacReviewedExportReasonErrorKey: @"destination_missing" }];
	}
	if (reviewedDocument == nil || self.document != reviewedDocument ||
		reviewedHeadlessDocument == nil ||
		reviewedDocument.headlessDocument != reviewedHeadlessDocument) {
		return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorDocumentChanged userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.", @"Export refusal after the open document changed while the save panel was open."),
			MADMacReviewedExportReasonErrorKey: @"document_changed" }];
	}
	MTPaper *activePaper = reviewedHeadlessDocument.paper;
	if (self.renderedPaperType != reviewedPaperType ||
		activePaper == nil || activePaper.paperType != reviewedPaperType) {
		return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorPaperChanged userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The paper size changed while the export panel was open; refresh and review the result before exporting.", @"Export refusal after the paper size changed while the save panel was open."),
			MADMacReviewedExportReasonErrorKey: @"paper_changed" }];
	}
	MADMacReviewedExport *legacyReview = [reviewedDocument legacyReviewedExportForQuery:reviewedQuery
																		 owner:self
																ordinaryResult:reviewedResult
																	 paperType:reviewedPaperType
																		 error:NULL];
	if (legacyReview == nil) {
		return MADViewerError(MADMacViewerErrorDocumentChanged, @"invalid_review",
			NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open."));
	}
	NSError *identityRefusal = [reviewedDocument refusalForReviewedExport:legacyReview owner:self];
	if (identityRefusal != nil) return identityRefusal;
	if (formatName == nil) {
		return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorUnknownFormat userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"Unknown export format.", @"Error when the export format identifier is unknown or missing."),
			MADMacReviewedExportReasonErrorKey: @"unknown_format" }];
	}
	return nil;
}

/// Completes the export panel for the document, node, result and paper captured
/// when the panel opened.  Identity is validated before any paper state or
/// destination is touched: a changed document, rendered/active paper, result,
/// refresh or query definition refuses with no side effects; cancellation is a
/// no-op.  A different current node selection still exports the captured node
/// snapshot, and a changed unrendered paper selection never mutates active paper.
- (BOOL)finishReviewedExportForDocument:(nullable MADMacDocument *)reviewedDocument
                       headlessDocument:(nullable MADHeadlessDocument *)reviewedHeadlessDocument
                                  query:(nullable RptqQuery *)reviewedQuery
                         reviewedResult:(nullable MADDataResult *)reviewedResult
                              paperType:(MTPaperType)reviewedPaperType
                                 format:(nullable NSString *)formatName
                                  toURL:(nullable NSURL *)url
                               accepted:(BOOL)accepted
                                  error:(NSError * _Nullable __autoreleasing *)error {
	if (!accepted) return YES;
	NSError *refusal = [self reviewedExportRefusalForDocument:reviewedDocument
											headlessDocument:reviewedHeadlessDocument
													   query:reviewedQuery
											  reviewedResult:reviewedResult
												   paperType:reviewedPaperType
													  format:formatName
													   toURL:url];
	if (refusal != nil) {
		if (error != NULL) *error = refusal;
		return NO;
	}
	MADMacReviewedExport *legacyReview = [reviewedDocument legacyReviewedExportForQuery:reviewedQuery
																		 owner:self
																ordinaryResult:reviewedResult
																	 paperType:reviewedPaperType
																		 error:NULL];
	if (legacyReview == nil) {
		if (error != NULL) *error = MADViewerError(MADMacViewerErrorDocumentChanged, @"invalid_review",
			NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open."));
		return NO;
	}
	return [self finishReviewedExportForReview:legacyReview format:formatName toURL:url accepted:YES error:error];
}

/// Legacy explicit-argument reviewed export.  It builds a legacy review
/// snapshot from the supplied values and runs the same reviewed validation and
/// export as the save-panel path.  The panel itself captures with
/// `captureReviewedExportWithError:` at open and completes with
/// `performReviewedExportForReview:`.
- (BOOL)exportReviewedQuery:(nullable RptqQuery *)query
			 reviewedResult:(nullable MADDataResult *)reviewedResult
					 format:(NSString *)formatName
					  toURL:(NSURL *)url
					  error:(NSError * _Nullable __autoreleasing *)error {
	return [self finishReviewedExportForDocument:self.document
								headlessDocument:self.document.headlessDocument
										   query:query
								  reviewedResult:reviewedResult
									   paperType:self.renderedPaperType
										  format:formatName
										   toURL:url
										accepted:YES
										   error:error];
}

#pragma mark - Reviewed Export Identity (R1.0D3D correction)

- (nullable MADMacReviewedExport *)captureReviewedExportWithError:(NSError * _Nullable __autoreleasing *)error {
	MADMacDocument *document = self.document;
	if (document == nil || document.headlessDocument == nil) {
		if (error != NULL) {
			*error = MADViewerError(MADMacViewerErrorNoDocument, @"no_document",
				NSLocalizedString(@"No report is open to export.", @"Export refusal when no report document is open."));
		}
		return nil;
	}
	return [document captureReviewedExportForQuery:document.selectedQuery
											 owner:self
										 paperType:self.renderedPaperType
											 error:error];
}

- (nullable NSError *)reviewedExportRefusalForReview:(nullable MADMacReviewedExport *)review
											  format:(nullable NSString *)formatName
											   toURL:(nullable NSURL *)url {
	if (url == nil) {
		return MADViewerError(MADMacViewerErrorNoDestination, @"destination_missing",
			NSLocalizedString(@"No destination was chosen for the export.", @"Export refusal when no destination URL was supplied."));
	}
	if (review == nil) {
		return MADViewerError(MADMacViewerErrorDocumentChanged, @"document_changed",
			NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open."));
	}
	MADMacDocument *document = self.document;
	if (review.owner == nil || review.owner != self ||
		review.document == nil || document == nil || document != review.document ||
		review.headlessDocument == nil || document.headlessDocument != review.headlessDocument) {
		return MADViewerError(MADMacViewerErrorDocumentChanged, @"document_changed",
			NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open."));
	}
	MTPaper *activePaper = review.headlessDocument.paper;
	if (self.renderedPaperType != review.paperType ||
		activePaper == nil || activePaper.paperType != review.paperType) {
		return MADViewerError(MADMacViewerErrorPaperChanged, @"paper_changed",
			NSLocalizedString(@"The paper size changed while the export panel was open; refresh and review the result before exporting.",
				@"Export refusal after the paper size changed while the save panel was open."));
	}
	NSError *documentRefusal = [document refusalForReviewedExport:review owner:self];
	if (documentRefusal != nil) return documentRefusal;
	if (formatName == nil) {
		return MADViewerError(MADMacViewerErrorUnknownFormat, @"unknown_format",
			NSLocalizedString(@"Unknown export format.", @"Error when the export format identifier is unknown or missing."));
	}
	return nil;
}

- (BOOL)finishReviewedExportForReview:(nullable MADMacReviewedExport *)review
							   format:(nullable NSString *)formatName
								toURL:(nullable NSURL *)url
							 accepted:(BOOL)accepted
								error:(NSError * _Nullable __autoreleasing *)error {
	if (!accepted) return YES;
	NSError *refusal = [self reviewedExportRefusalForReview:review format:formatName toURL:url];
	if (refusal != nil) {
		if (error != NULL) *error = refusal;
		return NO;
	}
	MADMacDocument *document = review.document;
	if (document == nil) {
		if (error != NULL) *error = MADViewerError(MADMacViewerErrorDocumentChanged, @"document_changed",
			NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open."));
		return NO;
	}
	NSError *exportError = nil;
	BOOL exported = NO;
	if (review.selectionKind == MADMacReviewedExportSelectionKindVerified) {
		exported = [document exportVerifiedReviewSynchronously:review format:formatName toURL:url error:&exportError];
	} else {
		exported = [self exportOrdinaryQuery:review.query format:formatName toURL:url error:&exportError];
	}
	if (!exported) {
		if (error != NULL) {
			*error = exportError ?: MADViewerError(MADMacViewerErrorExportFailed, @"export_failed",
				NSLocalizedString(@"The report could not be exported.", @"Fallback error when an exporter reports failure without an error object."));
		}
		return NO;
	}
	return YES;
}

/// Completes the export for a review captured when the panel opened.  Ordinary
/// reviews export synchronously.  A verified review runs fresh whole-entry
/// verification on a background queue with its operation-scoped cancellation
/// token; only the existing exporter/writer streaming, final revalidation and
/// atomic replacement run on the main thread.  The completion is delivered on
/// the main thread and never writes for a detached, cancelled or superseded
/// review.
- (void)performReviewedExportForReview:(nullable MADMacReviewedExport *)review
								format:(nullable NSString *)formatName
								 toURL:(nullable NSURL *)url
							completion:(void (^)(BOOL exported, NSError * _Nullable error))completion {
	NSError *refusal = [self reviewedExportRefusalForReview:review format:formatName toURL:url];
	if (refusal != nil) {
		if (completion) completion(NO, refusal);
		return;
	}
	MADMacDocument *document = review.document;
	if (document == nil) {
		if (completion) completion(NO, MADViewerError(MADMacViewerErrorDocumentChanged, @"document_changed",
			NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.")));
		return;
	}
	if (review.selectionKind == MADMacReviewedExportSelectionKindOrdinary) {
		NSError *exportError = nil;
		BOOL exported = [self exportOrdinaryQuery:review.query format:formatName toURL:url error:&exportError];
		if (!exported && exportError == nil) {
			exportError = MADViewerError(MADMacViewerErrorExportFailed, @"export_failed",
				NSLocalizedString(@"The report could not be exported.", @"Fallback error when an exporter reports failure without an error object."));
		}
		if (completion) completion(exported, exported ? nil : exportError);
		return;
	}
	// A newer verified export supersedes and cancels any verification still in
	// flight; the prior completion refuses without writing its destination.
	[self.activeVerifiedExportCancellation cancel];
	MADReportExportCancellation *token = [[MADReportExportCancellation alloc] init];
	self.activeVerifiedExportCancellation = token;
	__weak typeof(self) weakSelf = self;
	[document verifyReviewedQueryForExport:review cancellation:token
								completion:^(MADVerifiedResultView * _Nullable view, NSError * _Nullable viewError) {
		__strong typeof(weakSelf) strongSelf = weakSelf;
		if (strongSelf == nil) return;
		if (strongSelf.activeVerifiedExportCancellation != token) {
			NSString *reason = token.isCancelled ? @"cancelled" : @"superseded";
			NSError *failure = viewError;
			if (failure == nil) {
				failure = MADViewerError(MADMacViewerErrorExportFailed, reason,
					token.isCancelled
						? NSLocalizedString(@"The export was cancelled.", @"Error when a cooperative cancellation interrupts an export.")
						: NSLocalizedString(@"The export was superseded; review the result again before exporting.",
							@"Export refusal when a newer action replaced the pending export."));
			}
			if (completion) completion(NO, failure);
			return;
		}
		if (view == nil || token.isCancelled) {
			NSError *failure = viewError;
			if (failure == nil) {
				failure = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The export was cancelled.", @"Error when a cooperative cancellation interrupts an export."),
					MADMacReviewedExportReasonErrorKey: @"cancelled" }];
			}
			if (strongSelf.activeVerifiedExportCancellation == token) strongSelf.activeVerifiedExportCancellation = nil;
			if (completion) completion(NO, failure);
			return;
		}
		NSError *lateRefusal = [strongSelf reviewedExportRefusalForReview:review format:formatName toURL:url];
		if (lateRefusal == nil &&
			(![view.queryIdentifier isEqualToString:review.queryIdentifier] ||
			 ![view.generation isEqualToString:(review.verifiedGeneration ?: @"")])) {
			lateRefusal = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed."),
				MADMacReviewedExportReasonErrorKey: @"generation_changed" }];
		}
		if (lateRefusal == nil && token.isCancelled) {
			lateRefusal = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The export was cancelled.", @"Error when a cooperative cancellation interrupts an export."),
				MADMacReviewedExportReasonErrorKey: @"cancelled" }];
		}
		if (lateRefusal != nil) {
			if (strongSelf.activeVerifiedExportCancellation == token) strongSelf.activeVerifiedExportCancellation = nil;
			if (completion) completion(NO, lateRefusal);
			return;
		}
		NSError *exportError = nil;
		BOOL exported = [document exportVerifiedQueryForReview:review
													   format:formatName
														toURL:url
												  consumeView:view
												 cancellation:token
														error:&exportError];
		if (!exported && exportError == nil) {
			exportError = MADViewerError(MADMacViewerErrorExportFailed, @"export_failed",
				NSLocalizedString(@"The report could not be exported.", @"Fallback error when an exporter reports failure without an error object."));
		}
		if (strongSelf.activeVerifiedExportCancellation == token) strongSelf.activeVerifiedExportCancellation = nil;
		if (completion) completion(exported, exported ? nil : exportError);
	}];
}

#pragma mark - Row Grid Data Source

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
	if (tableView == _rowGridView) return (NSInteger)_gridRows.count;
	return 0;
}

- (nullable NSString *)gridValueAtRow:(NSInteger)row columnIndex:(NSInteger)columnIndex {
	if (row < 0 || (NSUInteger)row >= _gridRows.count) return nil;
	if (columnIndex < 0 || (NSUInteger)columnIndex >= _rowGridView.numberOfColumns) return nil;
	NSString *key = _rowGridView.tableColumns[(NSUInteger)columnIndex].identifier;
	id value = _gridRows[(NSUInteger)row][key];
	if (value == nil || value == [NSNull null]) return @"";
	return [value isKindOfClass:[NSString class]] ? value : [value description];
}

- (nullable NSView *)tableView:(NSTableView *)tableView
			viewForTableColumn:(nullable NSTableColumn *)tableColumn
						   row:(NSInteger)row {
	if (tableView != _rowGridView || tableColumn == nil) return nil;
	NSInteger columnIndex = (NSInteger)[_rowGridView.tableColumns indexOfObject:tableColumn];
	NSTextField *cell = [tableView makeViewWithIdentifier:@"MADRowGridCell" owner:self];
	if (cell == nil) {
		cell = [NSTextField labelWithString:@""];
		cell.identifier = @"MADRowGridCell";
		cell.font = [NSFont systemFontOfSize:11.0];
		cell.lineBreakMode = NSLineBreakByTruncatingTail;
	}
	cell.stringValue = [self gridValueAtRow:row columnIndex:columnIndex] ?: @"";
	return cell;
}

#pragma mark - Export Dialog with Format Selection

- (NSSavePanel *)configureExportSavePanel:(NSSavePanel *)panel {
	if (panel == nil) {
		panel = [NSSavePanel savePanel];
	}
	_activeExportSavePanel = panel;

	NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, 44)];
	NSTextField *formatLabel = [NSTextField labelWithString:NSLocalizedString(@"Export Format:", @"Export save panel label for the format popup.")];
	formatLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
	formatLabel.frame = NSMakeRect(16, 12, 100, 20);

	_exportFormatPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(120, 8, 224, 28) pullsDown:NO];
	_exportFormatPopup.target = self;
	_exportFormatPopup.action = @selector(exportSavePanelFormatChanged:);

	NSArray<NSString *> *preferredOrder = @[@"pdf", @"html", @"html-flow", @"csv", @"json", @"json-report", @"text"];
	BOOL isReportRoot = [_document queryIsReportRoot:_document.selectedQuery];
	for (NSString *fmt in preferredOrder) {
		// json-report is root-only in the engine; do not offer it for a source.
		if ([fmt isEqualToString:@"json-report"] && !isReportRoot) continue;
		Class<MADReportExporting> cls = [MADReportExporterRegistry exporterClassForFormat:fmt];
		if (cls != Nil && [cls isAvailable]) {
			NSString *ext = [cls fileExtension] ?: fmt;
			NSString *title = [MADMacViewerViewController friendlyTitleForExporterFormat:fmt extension:ext];
			[_exportFormatPopup addItemWithTitle:title];
			_exportFormatPopup.lastItem.representedObject = fmt;
		}
	}
	[_exportFormatPopup selectItemAtIndex:0];

	[accessory addSubview:formatLabel];
	[accessory addSubview:_exportFormatPopup];
	panel.accessoryView = accessory;

	NSString *baseName = _document.displayName.stringByDeletingPathExtension ?: @"Report";
	panel.nameFieldStringValue = [NSString stringWithFormat:@"%@.pdf", baseName];
	[self applySelectedExportFormatToSavePanel:panel];
	return panel;
}

- (void)exportSavePanelFormatChanged:(NSPopUpButton *) __unused sender {
	if (_activeExportSavePanel != nil) {
		[self applySelectedExportFormatToSavePanel:_activeExportSavePanel];
	}
}

- (void)applySelectedExportFormatToSavePanel:(NSSavePanel *)panel {
	NSString *formatName = _exportFormatPopup.selectedItem.representedObject ?: @"pdf";
	Class<MADReportExporting> cls = [MADReportExporterRegistry exporterClassForFormat:formatName];
	if (cls == Nil) return;

	NSString *ext = [cls fileExtension] ?: @"txt";
	UTType *contentType = [UTType typeWithFilenameExtension:ext];
	if (contentType != nil) {
		panel.allowedContentTypes = @[contentType];
	}
	NSString *currentName = panel.nameFieldStringValue;
	NSString *stem = currentName.stringByDeletingPathExtension;
	if (stem.length == 0) {
		stem = _document.displayName.stringByDeletingPathExtension ?: @"Report";
	}
	panel.nameFieldStringValue = [NSString stringWithFormat:@"%@.%@", stem, ext];
}

- (nullable NSError *)exportReadinessErrorWithResult:(nullable MADDataResult *)result {
	if (_document == nil || _document.headlessDocument == nil) {
		return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorNoDocument userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"No report is open to export.", @"Export refusal when no report document is open.") }];
	}
	if (self.activeRefreshGeneration != 0 || [_document isRefreshInFlight]) {
		return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorExportFailed userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"A refresh is in progress. Wait for it to finish, then review the result before exporting.",
														@"Export refusal while a refresh is still running.") }];
	}
	NSError *captureError = nil;
	MADMacReviewedExport *review = [_document captureReviewedExportForQuery:_document.selectedQuery
																	 owner:self
																 paperType:self.renderedPaperType
																	 error:&captureError];
	if (review == nil) {
		id reason = captureError.userInfo[MADMacReviewedExportReasonErrorKey];
		if (result == nil && [reason isKindOfClass:[NSString class]] && [reason isEqualToString:@"no_result"]) {
			return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorExportFailed userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"This report has no result to export. Refresh the report, then export the result you review.",
															@"Export refusal when no result exists yet; tells the user to refresh explicitly.") }];
		}
		return captureError ?: [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorExportFailed userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The displayed result cannot be exported. Refresh the report before exporting.",
														@"Fallback export refusal when the reviewed result identity is unavailable.") }];
	}
	if (review.selectionKind == MADMacReviewedExportSelectionKindVerified) return nil;
	if (result == nil) {
		return [NSError errorWithDomain:MADMacViewerErrorDomain code:MADMacViewerErrorExportFailed userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"This report has no result to export. Refresh the report, then export the result you review.",
														@"Export refusal when no result exists yet; tells the user to refresh explicitly.") }];
	}
	if (review.ordinaryResult == nil || result != review.ordinaryResult ||
		![result.identifier isEqualToString:(review.ordinaryResultIdentifier ?: @"")]) {
		return [NSError errorWithDomain:@"MADMacDocument" code:22 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed."),
			MADMacReviewedExportReasonErrorKey: @"result_changed" }];
	}
	return nil;
}

- (void)presentExportRefusalWithError:(NSError *)error {
	if (error == nil) return;
	MADLogInfo("export refused code=%ld", (long)error.code);
	NSString *message = error.localizedDescription ?: NSLocalizedString(@"The report could not be exported.", @"Fallback error when an exporter reports failure without an error object.");
	NSString *reason = error.localizedFailureReason;
	NSString *detail = (reason.length > 0 && ![message containsString:reason])
		? [NSString stringWithFormat:@"%@ %@", message, reason] : message;
	NSWindow *win = self.view.window;
	if (win != nil && win.isVisible) {
		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleWarning;
		alert.messageText = NSLocalizedString(@"Export Unavailable", @"Alert title when Export cannot proceed.");
		alert.informativeText = detail;
		[alert addButtonWithTitle:NSLocalizedString(@"OK", @"Default acknowledgement button title.")];
		[alert beginSheetModalForWindow:win completionHandler:nil];
	} else {
		[self setStatusMessage:NSLocalizedString(@"Export unavailable.", @"Viewer status line when an export action is refused.") color:[NSColor systemOrangeColor] detail:detail];
	}
}

- (void)updateExportButtonAvailability {
	if (_exportButton == nil) return;
	BOOL hasDocument = _document != nil && _document.headlessDocument != nil;
	BOOL refreshing = self.activeRefreshGeneration != 0 || (_document != nil && [_document isRefreshInFlight]);
	MADDataResult *selectedResult = hasDocument ? [_document resultForQuery:_document.selectedQuery] : nil;
	if (hasDocument) (void)[_document resolveVerifiedDeliveryIfProvisionedWithError:NULL];
	BOOL verifiedMode = hasDocument && [_document isVerifiedDeliveryProvisioned];
	BOOL verified = !refreshing && (selectedResult != nil || verifiedMode) &&
		hasDocument && [_document isReviewedResult:selectedResult currentForQuery:_document.selectedQuery error:NULL];
	_exportButton.enabled = hasDocument && !refreshing && verified;
	_exportButton.toolTip = refreshing
		? NSLocalizedString(@"Wait for the refresh to finish before exporting.", @"Tooltip for the disabled export button while a refresh runs.")
		: NSLocalizedString(@"Export the report as PDF, HTML, CSV, JSON, or text (⌘E).", @"Tooltip for the viewer export button.");
}

- (void)showEmptyStateWithIdentifier:(NSString *)identifier
							   title:(NSString *)title
							 message:(NSString *)message
						allowsRefresh:(BOOL)allowsRefresh {
	if (_emptyStateView == nil) return;
	self.emptyStateStateIdentifier = identifier;
	_emptyStateTitleLabel.stringValue = title ?: @"";
	_emptyStateMessageLabel.stringValue = message ?: @"";
	_emptyStateRefreshButton.enabled = allowsRefresh;
	_emptyStateView.accessibilityIdentifier = [NSString stringWithFormat:@"MADMacViewerEmptyState.%@", identifier ?: @"unknown"];
	_emptyStateView.accessibilityLabel = title;
	_emptyStateView.accessibilityHelp = message;
	_emptyStateRefreshButton.accessibilityHelp = message;
	_emptyStateView.hidden = NO;
}

- (void)hideEmptyState {
	self.emptyStateStateIdentifier = nil;
	if (_emptyStateView != nil) _emptyStateView.hidden = YES;
}

- (void)exportReportAction:(id) __unused sender {
	MADLogInfo("export action");
	MADDataResult *result = [self currentSelectionResult];
	NSError *refusal = [self exportReadinessErrorWithResult:result];
	if (refusal != nil) {
		[self presentExportRefusalWithError:refusal];
		return;
	}
	[self presentExportPanel];
}

- (void)presentExportPanel {
	// Capture the actual reviewed identity (selection kind, result/publication/
	// generation, context, parameters and paper) before the sheet runs.  The
	// completion handler exports exactly that capture or refuses; it never
	// recaptures the current selection/result or accepts a delivery resolved at
	// completion.
	NSError *captureError = nil;
	MADMacReviewedExport *review = [self captureReviewedExportWithError:&captureError];
	if (review == nil) {
		[self presentExportRefusalWithError:captureError ?: MADViewerError(MADMacViewerErrorExportFailed, @"invalid_review",
			NSLocalizedString(@"The displayed result cannot be exported. Refresh the report before exporting.",
				@"Fallback export refusal when the reviewed result identity is unavailable."))];
		return;
	}
	NSSavePanel *panel = [self configureExportSavePanel:[NSSavePanel savePanel]];
	NSWindow *win = self.view.window;
	__weak typeof(self) weakSelf = self;
	void (^handler)(NSModalResponse) = ^(NSModalResponse response) {
		__strong typeof(weakSelf) strongSelf = weakSelf;
		if (!strongSelf) return;
		strongSelf.activeExportSavePanel = nil;
		BOOL accepted = (response == NSModalResponseOK && panel.URL != nil);
		NSString *formatName = accepted
			? (strongSelf.exportFormatPopup.selectedItem.representedObject ?: @"pdf") : nil;
		if (!accepted) {
			NSError *ignored = nil;
			(void)[strongSelf finishReviewedExportForReview:review format:nil toURL:nil accepted:NO error:&ignored];
			return;
		}
		__weak typeof(strongSelf) weakCompletion = strongSelf;
		[strongSelf performReviewedExportForReview:review
											format:formatName
											 toURL:panel.URL
										completion:^(BOOL exported, NSError * _Nullable err) {
			__strong typeof(weakCompletion) completionSelf = weakCompletion;
			if (!completionSelf) return;
			if (!exported) {
				if (err == nil) {
					err = MADViewerError(MADMacViewerErrorExportFailed, @"export_failed",
						NSLocalizedString(@"The report could not be exported.", @"Fallback error when an exporter reports failure without an error object."));
				}
				[NSApp presentError:err];
			} else {
				NSString *message = [[NSString alloc] initWithFormat:NSLocalizedString(@"Exported %1$@ to %2$@", @"Viewer status line after a successful export. %1$@ is the format, %2$@ the file name."),
									 formatName.uppercaseString,
									 panel.URL.lastPathComponent];
				[completionSelf setStatusMessage:message color:[NSColor systemGreenColor]];
			}
		}];
	};

	if (win != nil) {
		[panel beginSheetModalForWindow:win completionHandler:handler];
	} else {
		handler([panel runModal]);
	}
}

#pragma mark - Print

- (BOOL)hasPrintablePages {
	return _pdfView != nil && _pdfView.document != nil &&
		_pdfView.document.pageCount > 0 && !self.displayedUsesRowGrid;
}

- (void)presentPrintRefusalWithMessage:(NSString *)message {
	NSString *title = NSLocalizedString(@"Print Unavailable", @"Alert title when Print cannot proceed.");
	NSWindow *win = self.view.window;
	if (win != nil && win.isVisible) {
		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleWarning;
		alert.messageText = title;
		alert.informativeText = message;
		[alert addButtonWithTitle:NSLocalizedString(@"OK", @"Default acknowledgement button title.")];
		[alert beginSheetModalForWindow:win completionHandler:nil];
	} else {
		[self setStatusMessage:message color:[NSColor systemOrangeColor]];
	}
}

- (void)printReportAction:(id) __unused sender {
	if (![self hasPrintablePages]) {
		NSString *message = [self isShowingRowGrid]
			? NSLocalizedString(@"This source has no report layout to print.", @"Print refusal for a layout-less source.")
			: NSLocalizedString(@"There are no rendered pages to print. Refresh the report, then print the pages you review.",
								@"Print refusal when no rendered pages are available; tells the user to refresh explicitly.");
		[self presentPrintRefusalWithMessage:message];
		return;
	}
	NSPrintInfo *printInfo = [NSPrintInfo sharedPrintInfo];
	[_pdfView printWithInfo:printInfo autoRotate:YES];
}

@end

#pragma mark - Refresh Details Sheet

@interface MADMacRefreshDetailsFlippedView : NSView
@end

@implementation MADMacRefreshDetailsFlippedView
- (BOOL)isFlipped { return YES; }
@end

@implementation MADMacRefreshDetailsViewController

- (instancetype)initWithDetails:(MADMacRefreshDetails *)details {
	if (self = [super initWithNibName:nil bundle:nil]) {
		_details = details;
	}
	return self;
}

- (NSTextField *)textFieldWithString:(NSString *)string
							   font:(NSFont *)font
							  color:(NSColor *)color
						 identifier:(NSString *)identifier
							label:(NSString *)label
							value:(NSString *)value {
	NSTextField *field = [NSTextField labelWithString:string ?: @""];
	field.font = font;
	field.textColor = color;
	field.lineBreakMode = NSLineBreakByWordWrapping;
	field.maximumNumberOfLines = 0;
	field.usesSingleLineMode = NO;
	field.cell.wraps = YES;
	field.translatesAutoresizingMaskIntoConstraints = NO;
	if (identifier.length > 0) field.identifier = identifier;
	field.accessibilityRole = NSAccessibilityStaticTextRole;
	field.accessibilityLabel = label ?: string;
	field.accessibilityValue = value ?: string;
	return field;
}

- (NSView *)rowViewForRow:(MADMacRefreshDetailRow *)row {
	NSStackView *rowStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
	rowStack.orientation = NSUserInterfaceLayoutOrientationVertical;
	rowStack.alignment = NSLayoutAttributeLeading;
	rowStack.spacing = 2.0;
	rowStack.translatesAutoresizingMaskIntoConstraints = NO;
	rowStack.accessibilityRole = NSAccessibilityGroupRole;
	rowStack.accessibilityLabel = row.label;
	rowStack.accessibilityValue = row.value;

	NSStackView *line = [[NSStackView alloc] initWithFrame:NSZeroRect];
	line.orientation = NSUserInterfaceLayoutOrientationHorizontal;
	line.alignment = NSLayoutAttributeFirstBaseline;
	line.spacing = 12.0;
	line.translatesAutoresizingMaskIntoConstraints = NO;
	line.accessibilityRole = NSAccessibilityGroupRole;
	line.accessibilityLabel = row.label;
	line.accessibilityValue = row.value;

	NSTextField *labelField = [self textFieldWithString:row.label
												   font:[NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium]
												  color:[NSColor secondaryLabelColor]
											 identifier:[NSString stringWithFormat:@"refreshDetails.%@.label", row.identifier]
													label:row.label
													value:row.label];
	labelField.accessibilityHelp = nil;
	[labelField setContentHuggingPriority:NSLayoutPriorityDefaultHigh forOrientation:NSLayoutConstraintOrientationHorizontal];
	[labelField.widthAnchor constraintEqualToConstant:170.0].active = YES;

	NSTextField *valueField = [self textFieldWithString:row.value
												   font:[NSFont systemFontOfSize:12.0]
												  color:[NSColor labelColor]
											 identifier:[NSString stringWithFormat:@"refreshDetails.%@.value", row.identifier]
													label:row.label
													value:row.value];
	valueField.accessibilityHelp = row.note;

	[line addArrangedSubview:labelField];
	[line addArrangedSubview:valueField];
	[rowStack addArrangedSubview:line];
	if (row.note.length > 0) {
		NSTextField *noteField = [self textFieldWithString:row.note
													  font:[NSFont systemFontOfSize:11.0]
													 color:[NSColor secondaryLabelColor]
												identifier:[NSString stringWithFormat:@"refreshDetails.%@.note", row.identifier]
													 label:row.note
													 value:row.note];
		[rowStack addArrangedSubview:noteField];
	}
	[line.widthAnchor constraintEqualToAnchor:rowStack.widthAnchor].active = YES;
	return rowStack;
}

- (void)loadView {
	NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 560, 560)];
	root.accessibilityRole = NSAccessibilityGroupRole;
	root.accessibilityLabel = _details.title;

	NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
	scrollView.hasVerticalScroller = YES;
	scrollView.autohidesScrollers = YES;
	scrollView.drawsBackground = NO;
	scrollView.borderType = NSNoBorder;
	scrollView.translatesAutoresizingMaskIntoConstraints = NO;

	MADMacRefreshDetailsFlippedView *documentView = [[MADMacRefreshDetailsFlippedView alloc] initWithFrame:NSMakeRect(0, 0, 560, 500)];
	documentView.translatesAutoresizingMaskIntoConstraints = NO;

	NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.alignment = NSLayoutAttributeLeading;
	stack.spacing = 10.0;
	stack.translatesAutoresizingMaskIntoConstraints = NO;
	stack.accessibilityRole = NSAccessibilityGroupRole;
	stack.accessibilityLabel = _details.title;

	NSTextField *titleField = [self textFieldWithString:_details.title
												  font:[NSFont systemFontOfSize:15.0 weight:NSFontWeightSemibold]
												 color:[NSColor labelColor]
											  identifier:@"refreshDetails.title"
												   label:_details.title
												   value:_details.title];
	[stack addArrangedSubview:titleField];
	[titleField.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;

	if (_details.unavailableMessage.length > 0) {
		NSTextField *messageField = [self textFieldWithString:_details.unavailableMessage
														 font:[NSFont systemFontOfSize:12.0]
														color:[NSColor secondaryLabelColor]
												   identifier:@"refreshDetails.message"
														label:_details.unavailableMessage
														value:_details.unavailableMessage];
		[stack addArrangedSubview:messageField];
		[messageField.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
	}

	for (MADMacRefreshDetailRow *row in _details.rows) {
		NSView *rowView = [self rowViewForRow:row];
		[stack addArrangedSubview:rowView];
		[rowView.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
	}

	[documentView addSubview:stack];
	[scrollView setDocumentView:documentView];

	NSButton *closeButton = [NSButton buttonWithTitle:NSLocalizedString(@"Close", @"Refresh details sheet button that closes the panel.")
											   target:self
											   action:@selector(closeAction:)];
	closeButton.bezelStyle = NSBezelStyleRounded;
	closeButton.translatesAutoresizingMaskIntoConstraints = NO;
	closeButton.identifier = @"refreshDetails.close";
	closeButton.accessibilityLabel = NSLocalizedString(@"Close", @"Refresh details sheet button that closes the panel.");
	closeButton.accessibilityRole = NSAccessibilityButtonRole;
	closeButton.keyEquivalent = @"\r";

	[root addSubview:scrollView];
	[root addSubview:closeButton];
	[NSLayoutConstraint activateConstraints:@[
		[scrollView.topAnchor constraintEqualToAnchor:root.topAnchor],
		[scrollView.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
		[scrollView.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
		[scrollView.bottomAnchor constraintEqualToAnchor:closeButton.topAnchor constant:-12.0],

		[closeButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20.0],
		[closeButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-16.0],

		[documentView.topAnchor constraintEqualToAnchor:scrollView.contentView.topAnchor],
		[documentView.leadingAnchor constraintEqualToAnchor:scrollView.contentView.leadingAnchor],
		[documentView.trailingAnchor constraintEqualToAnchor:scrollView.contentView.trailingAnchor],
		[documentView.widthAnchor constraintEqualToAnchor:scrollView.contentView.widthAnchor],

		[stack.topAnchor constraintEqualToAnchor:documentView.topAnchor constant:16.0],
		[stack.leadingAnchor constraintEqualToAnchor:documentView.leadingAnchor constant:20.0],
		[stack.trailingAnchor constraintEqualToAnchor:documentView.trailingAnchor constant:-20.0],
		[stack.bottomAnchor constraintEqualToAnchor:documentView.bottomAnchor constant:-16.0],
	]];
	self.view = root;
}

- (void)closeAction:(nullable id) __unused sender {
	NSWindow *window = self.view.window;
	if (window == nil) return;
	if (window.sheetParent != nil) {
		[window.sheetParent endSheet:window returnCode:NSModalResponseOK];
	} else {
		[window close];
	}
}

@end
