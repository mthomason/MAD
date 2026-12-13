//
//  MADDatabaseConnectionSQLServer.h
//  MAD
//
//  Created by Michael Thomason on 3/19/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MTDatabaseConnectionSqlServer_h
#define Reports_MTDatabaseConnectionSqlServer_h

#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseDriverRegistry.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>

@interface MADDatabaseConnectionSQLServer : MADDatabaseConnection <MADDatabaseConnectionConstructors, MADDatabaseConnectionsProperties, MADConnectionsPropertiesProtocol, MADDatabaseDriver, MADDatabaseTransportConfiguration, NSCopying>
	
	- (instancetype)initWithHost:(NSString *)host
						  server:(NSString *)server
						database:(NSString *)database
						 andPort:(NSInteger)port;


@property (copy, nonatomic, nullable) NSString *transportMode;
@property (copy, nonatomic, nullable) NSString *transportServerName;
@property (copy, nonatomic, nullable) NSString *transportTrustPolicy;
@property (copy, nonatomic, nullable) NSString *transportCAPath;
@property (copy, nonatomic, nullable) NSString *transportCAContentSha256;
@end

#endif
