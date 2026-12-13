//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIConnectionSupport.h
//  mad
//
//  The one connection factory for a MADQL source descriptor, shared by the
//  standalone executor, the authoring commands and the live catalog capture.
//  The transport fields come from the descriptor, so a caller cannot build a
//  connection with a weaker policy than the endpoint it authorized.
//

#ifndef MAD_MADCLIConnectionSupport_h
#define MAD_MADCLIConnectionSupport_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

#import <MAD/MADQLSource.h>

@class MADDatabaseConnection;

NS_ASSUME_NONNULL_BEGIN

/// Builds the driver connection for `source`, applying its transport mode,
/// server name, trust policy and authorized CA bytes.  Answers nil with an
/// `E_SOURCE`/`E_UNSUPPORTED` error when the driver is absent, a SQLite file
/// is missing, or the source is incomplete.
FOUNDATION_EXPORT MADDatabaseConnection * _Nullable
MADCLIConnectionForSource(MADQLSourceDescriptor *source, NSError * _Nullable * _Nullable error);

/// Applies a source's transport configuration to a connection that conforms
/// to `MADDatabaseTransportConfiguration`.  Returns the same connection.
FOUNDATION_EXPORT MADDatabaseConnection * _Nullable
MADCLIConfigureTransport(MADDatabaseConnection * _Nullable connection,
						 MADQLSourceDescriptor *source);

NS_ASSUME_NONNULL_END

#endif
