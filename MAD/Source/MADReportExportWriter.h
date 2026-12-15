//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExportWriter.h
//  MAD
//
//  The one place an exporter's bytes reach a destination, so a format that writes a
//  file and one that writes the standard output behave the same way (and a format
//  added later does not have to re-derive what "no --out" means).
//

#ifndef MAD_MADReportExportWriter_h
#define MAD_MADReportExportWriter_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADReportExportWriter : NSObject

/// Writes UTF-8 bytes for `string` to url, or to the standard output when url is nil.
+ (BOOL)writeString:(NSString *)string toURL:(nullable NSURL *)url error:(NSError * _Nullable __autoreleasing *)error;

/// The same for bytes a format produced itself.
+ (BOOL)writeData:(NSData *)data toURL:(nullable NSURL *)url error:(NSError * _Nullable __autoreleasing *)error;

/// Opens a streaming writer.  A nil url writes to standard output; a file URL
/// writes to a sibling staging file and replaces the destination only when
/// -finishWithError: succeeds, so a failed write leaves the previous
/// destination byte-for-byte unchanged.
+ (nullable instancetype)streamingWriterToURL:(nullable NSURL *)url
										error:(NSError * _Nullable __autoreleasing *)error;

/// Appends bytes to the stream.  Returns NO and fills `error` after a write
/// failure; later calls fail with the same error.
- (BOOL)writeData:(NSData *)data error:(NSError * _Nullable __autoreleasing *)error;

/// Appends a UTF-8 string to the stream.
- (BOOL)writeString:(NSString *)string error:(NSError * _Nullable __autoreleasing *)error;

/// Flushes, closes and (for a file destination) atomically replaces the
/// destination.  Returns NO and fills `error` when any step failed, removing
/// the staging file and leaving the destination untouched.
- (BOOL)finishWithError:(NSError * _Nullable __autoreleasing *)error;

/// Abandons the stream and removes any staging file.  Idempotent.
- (void)cancel;

@end

NS_ASSUME_NONNULL_END

#endif
