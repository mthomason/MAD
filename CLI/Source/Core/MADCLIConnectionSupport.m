//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIConnectionSupport.m
//  mad
//

#import "MADCLIConnectionSupport.h"
#import "MADCLIKit.h"

#import <MAD/MADQLError.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADMySQL/MADDatabaseConnectionMySql.h>
#import <MADPostgres/MADDatabaseConnectionPostgres.h>
#import <MADTdsClient/MADDatabaseConnectionSQLServer.h>

MADDatabaseConnection *MADCLIConfigureTransport(MADDatabaseConnection *connection,
												MADQLSourceDescriptor *source) {
	if (connection != nil && [connection conformsToProtocol: @protocol(MADDatabaseTransportConfiguration)]) {
		id <MADDatabaseTransportConfiguration> transport = (id)connection;
		transport.transportMode = source.transportMode;
		transport.transportServerName = source.transportServerName;
		transport.transportTrustPolicy = source.transportTrustPolicy;
		transport.transportCAPath = source.transportCAPath;
		transport.transportCAContentSha256 = source.transportCAAnchorSha256;
	}
	return connection;
}

MADDatabaseConnection *MADCLIConnectionForSource(MADQLSourceDescriptor *source, NSError **error) {
	MADCLITestTraceEvent(@"source-open", source.logicalName);
	if (source.isSQLite) {
		NSFileManager *fileManager = [NSFileManager defaultManager];
		BOOL directory = NO;
		if (![fileManager fileExistsAtPath: source.filePath isDirectory: &directory] || directory) {
			if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
											   [NSString stringWithFormat: @"The SQLite file '%@' does not exist.", source.filePath],
											   @"connect", source.logicalName, nil);
			return nil;
		}
		return [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: [NSURL fileURLWithPath: source.filePath]];
	}
	if ([source.driverToken isEqualToString: @"mysql"]) {
		return MADCLIConfigureTransport([[MADDatabaseConnectionMySql alloc] initWithHost: source.host
																				database: source.database
																				andPort: source.port], source);
	}
	if ([source.driverToken isEqualToString: @"postgres"]) {
		return MADCLIConfigureTransport([[MADDatabaseConnectionPostgres alloc] initWithHost: source.host
																				   database: source.database
																					andPort: source.port], source);
	}
	if ([source.driverToken isEqualToString: @"sqlserver"]) {
		return MADCLIConfigureTransport([[MADDatabaseConnectionSQLServer alloc] initWithHost: source.host
																					 server: source.instance ?: source.host
																				   database: source.database
																					andPort: source.port], source);
	}
	if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
									   [NSString stringWithFormat: @"The driver '%@' is not available.", source.driverToken],
									   @"connect", source.logicalName, nil);
	return nil;
}
