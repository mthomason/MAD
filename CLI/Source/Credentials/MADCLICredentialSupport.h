//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLICredentialSupport.h
//  mad
//
//  The one place a live command turns its AUTH selector into a credential for
//  each source.  It resolves the whole set before the executor opens a single
//  connection, so a changed endpoint or a missing second binding fails closed
//  with no database traffic.
//

#ifndef MAD_MADCLICredentialSupport_h
#define MAD_MADCLICredentialSupport_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

#import <MAD/MADQLSource.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADEndpointDescriptor.h>
#import <MADFoundation/MADCredentialIndexStore.h>
#import <MADFoundation/MADCredentialProvider.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADCLICredentialContextKind) {
	MADCLICredentialContextKindSourcesFile = 0,
	MADCLICredentialContextKindDocument = 1,
};

@interface MADCLICredentialRequest : NSObject

/// The password-bearing sources only, by logical name.
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *sources;

@property (nonatomic) MADCLICredentialContextKind kind;
/// The canonical absolute path of the bindings file or the `.mad` document.
@property (copy, nonatomic) NSString *canonicalPath;
/// Document context only: source name -> positive query identifier.
@property (copy, nonatomic) NSDictionary<NSString *, NSNumber *> *queryIdentifiers;

/// The AUTH selector, already read from the command options.
@property (copy, nonatomic, nullable) NSString *storeMode;			// "user"
@property (copy, nonatomic, nullable) NSString *credentialMapPath;
@property (copy, nonatomic, nullable) NSString *credentialDirectory;
@property (nonatomic) BOOL prompt;
@property (nonatomic) BOOL credentialsStdin;
@property (nonatomic) BOOL passwordStdin;
@property (copy, nonatomic, nullable) NSString *userName;
@property (copy, nonatomic, nullable) NSString *expectedEndpointSha256;

@end

/// Resolves a MADCredential per password-bearing source.  Returns nil and
/// fills an `MADQLErrorDomain` error with an `E_CREDENTIAL`/`E_SOURCE` code
/// when any required binding, profile or secret is missing, disabled or bound
/// to a different endpoint.  A request with no password-bearing source
/// returns an empty dictionary (and rejects an AUTH selector).
FOUNDATION_EXPORT NSDictionary<NSString *, MADCredential *> * _Nullable
MADCLIResolveSourceCredentials(MADCLIContext *context,
							   MADCLICredentialRequest *request,
							   NSError * _Nullable * _Nullable error);

/// The normalized endpoint for a MADQL source.  SQLite gets auth "none" and a
/// file path; a server source gets auth "password" and its transport policy.
FOUNDATION_EXPORT MADEndpointDescriptor * _Nullable
MADCLIEndpointForSource(MADQLSourceDescriptor *source, NSError * _Nullable * _Nullable error);

/// Applies the per-invocation `--transport`, `--server-name`, `--trust` and
/// `--ca` overrides to the named sources (nil means all), replacing entries in
/// `sources`.  A managed endpoint comparison still sees the resulting policy,
/// so an override that differs from a saved binding fails closed.  Returns NO
/// with an E_USAGE or E_UNSUPPORTED error when an override is malformed or the
/// build cannot enforce it.
FOUNDATION_EXPORT BOOL MADCLIApplyTransportOverrides(MADCLIContext *context,
													 NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *sources,
													 NSArray<NSString *> * _Nullable names,
													 NSError * _Nullable * _Nullable error);

/// The canonical absolute path used as a binding's path: standardized and with
/// symlinks resolved when the file exists.
FOUNDATION_EXPORT NSString *MADCLICanonicalExistingPath(NSString *path);

/// A credential failure with a stable reason in the machine envelope.
FOUNDATION_EXPORT NSError *MADCLICredentialFailure(NSString *reason,
												   NSString *message,
												   NSString * _Nullable sourceName,
												   NSString * _Nullable phase);

/// The user index store, or the service map at `mapPath` when one is named.
FOUNDATION_EXPORT MADCredentialIndexStore * _Nullable
MADCLICredentialIndexStoreForMapPath(NSString * _Nullable mapPath, NSError * _Nullable * _Nullable error);

/// The provider that matches the store: keychain on Apple, Credential Manager
/// on Windows, the service map when one is named, and an explicit unsupported
/// provider elsewhere.
FOUNDATION_EXPORT id<MADCredentialProvider> _Nullable
MADCLICredentialProviderForIndex(MADCredentialIndex *index,
								 NSString * _Nullable mapPath,
								 NSString * _Nullable credentialDirectory,
								 NSError * _Nullable * _Nullable error);

/// The compiled native user-store provider for this platform (libsecret on
/// Linux, Keychain on Apple, Credential Manager on Windows, or the explicit
/// unavailable provider on a build without libsecret).
FOUNDATION_EXPORT id<MADCredentialProvider> MADCLINativeUserCredentialProvider(void);

/// Reads the AUTH selector from options into `request`.  Returns NO with an
/// `E_USAGE`/`E_CREDENTIAL` error when more than one selector is present or
/// when --non-interactive meets --prompt.  Passwords are never accepted in
/// argv: --credentials was removed with the legacy dispatcher.
FOUNDATION_EXPORT BOOL MADCLIApplyAuthOptions(MADCLIContext *context,
											  MADCLICredentialRequest *request,
											  NSError * _Nullable * _Nullable error);

@class MADQLDocumentStoredProgram;
@class RptqQuery;

/// The deterministic source-name to query-identifier mapping for a revision-5
/// MADQL document.  Each stored source symbol gets a representative query row
/// (an existing query in that source's database, or a stable synthetic row for
/// a source without its own query row).  The credential template and refresh
/// both use this function so a service-map binding can address every source.
FOUNDATION_EXPORT NSDictionary<NSNumber *, NSString *> * _Nullable
MADCLIQueryIdentifiersForMADQLSources(id<MADDocumentDataProtocol> document,
									  MADQLDocumentStoredProgram *program,
									  NSArray<RptqQuery *> * _Nullable * _Nullable outRepresentatives,
									  NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
