//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIAuthoringSources.h
//  mad
//
//  Bindings, document endpoints and captured schemas for the authoring
//  commands.  The same descriptor a live check uses is the descriptor save
//  stores, so a document cannot be built against an endpoint the bindings did
//  not name.
//

#ifndef MAD_MADCLIAuthoringSources_h
#define MAD_MADCLIAuthoringSources_h

#import <Foundation/Foundation.h>

#import <MAD/MADQLSource.h>
#import <MADFoundation/MADCredential.h>

@class RptqDatabase, RptqDocument, MADCLISourceSnapshot, MADHeadlessDocument;

NS_ASSUME_NONNULL_BEGIN

@interface MADCLIBindingsSet : NSObject
@property (copy, nonatomic) NSString *path;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *sources;
+ (nullable instancetype)bindingsWithPath:(NSString *)path
								 document:(nullable MADHeadlessDocument *)document
									error:(NSError * _Nullable * _Nullable)error;
@end

/// The logical names and descriptors for a document's physical leaves.  A
/// standalone report's single leaf takes the document's basename; a composed
/// document uses each leaf query's name.
FOUNDATION_EXPORT NSDictionary<NSString *, MADQLSourceDescriptor *> *
MADCLISourceDescriptorsForDocument(MADHeadlessDocument *document,
								   NSError * _Nullable * _Nullable error);

/// The snapshot of a document leaf's stored schema, without connecting.  The
/// endpoint digest is the stored endpoint's, so a same-endpoint migration can
/// prove the captured catalog belongs to the document's own endpoint.
FOUNDATION_EXPORT MADCLISourceSnapshot * _Nullable
MADCLISnapshotForDatabase(RptqDatabase *database,
						  NSString *logicalName,
						  NSURL * _Nullable documentURL,
						  NSError * _Nullable * _Nullable error);

/// A live capture for one descriptor.  Credentials are resolved by the caller
/// before this runs; this is the only place the capture opens a connection.
FOUNDATION_EXPORT MADCLISourceSnapshot * _Nullable
MADCLICaptureSnapshot(MADQLSourceDescriptor *source,
					  MADCredential * _Nullable credential,
					  NSError * _Nullable * _Nullable error);

/// The stored driver token for a database row.
FOUNDATION_EXPORT NSString *MADCLIDriverTokenForDatabase(RptqDatabase *database);

/// The descriptor for one database row.  `documentURL` resolves a relative
/// SQLite path the way the document always has.
FOUNDATION_EXPORT MADQLSourceDescriptor * _Nullable
MADCLISourceDescriptorForDatabase(NSString *name,
								  RptqDatabase *database,
								  NSURL * _Nullable documentURL,
								  NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
