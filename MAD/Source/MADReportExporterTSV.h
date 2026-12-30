//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterTSV.h
//  MAD
//
//  TSV writes MADReportExportSource.columnKeys in order as a header, followed by
//  one record per row. Fields are separated by TAB and every record ends in LF.
//  A field containing TAB, CR, LF or a double quote is enclosed in double quotes,
//  with each embedded double quote doubled. Values use the same column-aware
//  stringForValue:columnKey: conversion as CSV (NULL is an empty field).
//

#ifndef MAD_MADReportExporterTSV_h
#define MAD_MADReportExporterTSV_h

#import <Foundation/Foundation.h>

#import <MAD/MADReportExporting.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADReportExporterTSV : NSObject <MADReportExporting>

+ (NSString *)escapedField:(NSString *)value;

@end

NS_ASSUME_NONNULL_END

#endif
