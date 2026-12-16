//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLDocumentRefresh.h
//  MAD
//
//  Executes a document's validated revision-5 MADQL definition and publishes
//  the root result through the same staged generation, publication and
//  telemetry contract as an ordinary/composed document refresh.  The executor
//  materializes the result in its private workspace; rows are copied into the
//  document's staged cache table and published only after the whole result has
//  been read without error.
//

#ifndef MAD_MADQLDocumentRefresh_h
#define MAD_MADQLDocumentRefresh_h

#import <Foundation/Foundation.h>
#import "MADQLBinding.h"
#import "MADQLSource.h"
#import "MADQLExecutor.h"
#import "MADDocumentDataProtocol.h"

NS_ASSUME_NONNULL_BEGIN

/// A minimal non-secret connection provider for a document's logical sources.
/// Credentials are supplied separately by the calling interface (CLI credential
/// resolution or the application's credential store); this type never discovers
/// or persists secrets.  Transport policy comes from each descriptor.
@interface MADQLDocumentProvider : NSObject <MADQLSourceConnectionProvider>

- (instancetype)initWithSources:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)sources
					credentials:(NSDictionary<NSString *, MADCredential *> *)credentials
	NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

- (void)closeAll;

@end

@interface MADQLDocumentRefresh : NSObject

/// Runs the stored MADQL definition of `document` with `provider`, sending
/// result rows into the staged cache table and publishing the generation.
/// `descriptors` are the resolved non-secret endpoints keyed by logical source
/// name (they may carry session-only endpoint/transport overrides); `catalog`
/// may be nil to use the document's stored schema.  Parameter values are
/// validated before any source is opened.  On failure the previous publication
/// and staged result are left as the caller found them.
+ (BOOL)refreshDocument:(id<MADDocumentDataProtocol>)document
			documentURL:(NSURL *)documentURL
			 descriptors:(nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)descriptors
				provider:(nullable id<MADQLSourceConnectionProvider>)provider
		 parameterValues:(nullable NSDictionary<NSString *, id> *)parameterValues
		  executionOptions:(nullable MADQLExecutionOptions *)options
			  traceOut:(NSArray<MADQLExecutionRecord *> * _Nullable * _Nullable)traceOut
				 error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
