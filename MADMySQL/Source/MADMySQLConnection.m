//
//  MADMySQLConnection.m
//  MADMySQL
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADMySQLConnection.h"

#import "MADMySQLServer.h"
#import "MADMySQLException.h"
#import "MADMySQLCommitException.h"
#import "MADMySQLRollbackException.h"

#import <Foundation/NSString.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSFileManager.h>

#import <MADAPI/MADDatabaseConnection.h>

#import <mysql.h>
#import <errmsg.h>
#import <ma_pvio.h>
#import <stdlib.h>
#import <string.h>

static NSString *const MADMySQLConnectErrorDomain = @"MADDatabaseMySQL";
static NSString *const MADMySQLErrorNumberKey = @"MySQLErrorNumberKey";
static NSString *const MADMySQLHostnameKey = @"MySQLHostnameKey";
static NSString *const MADMySQLSchemaKey = @"MySQLSchemaKey";

// `require` promises encryption, not identity.  MariaDB's pre-authentication
// "SSL is required, but the server does not support it" check only runs when
// certificate verification is enabled, so require enables it and installs this
// callback: the handshake must be encrypted, but no certificate is judged.
// Without it, a server without TLS would be authenticated in cleartext and the
// post-connect cipher check would only notice after the password was sent.
//
// The connector records certificate errors in tls_verify_status and later
// refuses a caching_sha2 login when it is nonzero.  Clearing it here is what
// makes "do not judge the certificate" true; the struct prefix is the pinned
// 3.4.11 layout, and the pre-authentication TLS check has already run.
typedef struct {
	void *data;
	MARIADB_PVIO *pvio;
} MADMySQLTLSView;

static int MADMySQLAcceptAnyCertificate(void *tls, unsigned int flags __unused) {
	MADMySQLTLSView *view = (MADMySQLTLSView *)tls;
	if (view != NULL && view->pvio != NULL && view->pvio->mysql != NULL) {
		view->pvio->mysql->net.tls_verify_status = 0;
	}
	return 0;
}

// `verify-ca` promises chain verification, not identity.  MariaDB couples
// hostname verification to certificate verification for a non-loopback target,
// so this callback judges every recorded failure except the hostname bit and
// then accepts the handshake.  A chain, period or revocation failure still
// rejects the connection.
static int MADMySQLVerifyCertificateChain(void *tls, unsigned int flags __unused) {
	MADMySQLTLSView *view = (MADMySQLTLSView *)tls;
	if (view == NULL || view->pvio == NULL || view->pvio->mysql == NULL) return 1;
	unsigned int status = view->pvio->mysql->net.tls_verify_status;
	if ((status & ~(unsigned int)MARIADB_TLS_VERIFY_HOST) != 0) return 1;
	view->pvio->mysql->net.tls_verify_status = 0;
	return 0;
}

@interface MADMySQLConnection ()

	@property(nonatomic, assign, readwrite) BOOL transactionsEnabled;
	@property(nonatomic, assign, readwrite) BOOL handleClosed;
	@property(nonatomic, assign, readwrite) unsigned int transportFailureCode;
	@property(nonatomic, assign, readwrite) BOOL transportFailureIsUnsupported;
	@property(nonatomic, readonly) BOOL connected;
	@property(nonatomic, readonly) MYSQL *mysqlHandle;
	/// The private copy of the verified CA bundle this connection's TLS handshake
	/// reads.  Removed when the handle closes.
	@property(nonatomic, copy, nullable) NSString *verifiedCAPath;

@end

@implementation MADMySQLConnection {
	unsigned int _recordedStatementErrorNumber;
	NSString *_recordedStatementErrorMessage;
}

#pragma mark -
#pragma mark Factories

+ (MADMySQLConnection *)connectToServers:(NSArray *)arrayOfServers {
	for (MADMySQLServer *server in arrayOfServers) {
		MADMySQLConnection *connection = [self connectToServer:server];
		if (connection != nil) {
			return connection;
		}
	}
	return nil;
}

+ (MADMySQLConnection *)connectToServer:(MADMySQLServer *)server {
	return [self connectToServer:server error:NULL];
}

+ (MADMySQLConnection *)connectToServer:(MADMySQLServer *)server error:(NSError * __autoreleasing *)error {
	MADMySQLConnection *connection = [[self alloc] init];
	if ([connection openWithServer:server]) {
		return connection;
	}
	// The failed connection carries the server's message on its handle; the
	// caller's error pointer is optional, so the write must be guarded.
	if (error != NULL) {
		*error = [connection connectionFailureError];
	}
	return nil;
}

#pragma mark -
#pragma mark Lifecycle

// The handle's storage is allocated here and handed to mysql_init, which
// leaves the client's free_me flag off: mysql_close tears down the session
// but does not free the struct, so the free below is this class's job.

- (instancetype)init {
	if ((self = [super init])) {
		_mysqlHandle = calloc(1, sizeof(MYSQL));
		mysql_init(_mysqlHandle);
	}
	return self;
}

- (void)dealloc {
	[self closeHandle];
	if (_mysqlHandle != NULL) {
		free(_mysqlHandle);
		_mysqlHandle = NULL;
	}
}

// Closes the session exactly once.  The struct's storage stays until -dealloc,
// which is the only owner allowed to free it: mysql_close tears down the
// client's session buffers but not the calloc'd struct.  -closeConnection: may
// have closed it already; the flag makes the second call a no-op.
- (void)closeHandle {
	if (_handleClosed || _mysqlHandle == NULL) {
		return;
	}
	mysql_close(_mysqlHandle);
	_handleClosed = YES;
	MADDatabaseRemoveVerifiedTrustCA(self.verifiedCAPath);
	self.verifiedCAPath = nil;
}

- (NSString *)description {
	return [[NSString alloc] initWithFormat:@"MADMySQLConnection (connected: %@, host: %@)",
			self.connected ? @"YES" : @"NO", self.server.host ?: @"(none)"];
}

#pragma mark -
#pragma mark Connecting

- (BOOL)openWithServer:(MADMySQLServer *)server {
	_server = server;

	if (server.connectionTimeout > 0) {
		unsigned int timeout = server.connectionTimeout;
		mysql_options(_mysqlHandle, MYSQL_OPT_CONNECT_TIMEOUT, &timeout);
	}

	NSString *mode = server.transportMode.lowercaseString ?: @"prefer";
	if ([mode isEqualToString: @"verify-full"] || [mode isEqualToString: @"verify-ca"]) {
		NSString *loopback = server.host.lowercaseString;
		BOOL localTarget = [loopback isEqualToString: @"127.0.0.1"] ||
			[loopback isEqualToString: @"::1"] || [loopback isEqualToString: @"localhost"];
		if (localTarget && [mode isEqualToString: @"verify-full"]) {
			// MariaDB's bundled auth plugin skips hostname verification for
			// loopback TCP targets, so this mode would verify less than its name
			// promises.  Refuse it instead of silently weakening the policy.
			self.transportFailureMessage = @"The MySQL client cannot verify a certificate server name on a loopback target.";
			self.transportFailureIsUnsupported = YES;
			return NO;
		}
		NSString *expected = server.transportServerName.length > 0 ? server.transportServerName : server.host;
		if (expected.length > 0 && ![expected.lowercaseString isEqualToString: server.host.lowercaseString]) {
			// This client has no SNI/server-name override; silently verifying the
			// endpoint host would not authorize the name the caller required.
			self.transportFailureMessage = @"The MySQL client cannot verify a server name that differs from the connection host.";
			self.transportFailureIsUnsupported = YES;
			return NO;
		}
		NSString *caPath = server.transportCAPath;
		if (caPath.length == 0) {
			// The bundled MariaDB client does not read the system trust store
			// implicitly; name the platform bundle explicitly or fail closed.
			for (NSString *candidate in @[ @"/etc/ssl/cert.pem",
										   @"/etc/ssl/certs/ca-certificates.crt",
										   @"/etc/pki/tls/certs/ca-bundle.crt" ]) {
				if ([[NSFileManager defaultManager] fileExistsAtPath: candidate]) {
					caPath = candidate;
					break;
				}
			}
		}
		if (caPath.length == 0) {
			self.transportFailureMessage = @"The MySQL client has no CA bundle for the required certificate verification.";
			self.transportFailureIsUnsupported = YES;
			return NO;
		}
		// The caller may have authorized this bundle by content.  Read it once,
		// refuse a mismatch, and give the connector a private copy of the same
		// bytes, so the file cannot be replaced between authorization and the
		// handshake.
		NSError *trustError = nil;
		NSString *verifiedPath = MADDatabaseVerifiedTrustCAPath(caPath, server.transportCAContentSha256, &trustError);
		if (verifiedPath == nil) {
			self.transportFailureMessage = trustError.localizedDescription ?:
				@"The TLS certificate authority bundle could not be verified for the connection.";
			self.transportFailureIsUnsupported = NO;
			self.transportFailureCode = CR_SSL_CONNECTION_ERROR;
			// A closed handle makes -connectionFailureError report the transport
			// code instead of reading an unconnected handle's errno.
			[self closeHandle];
			return NO;
		}
		self.verifiedCAPath = verifiedPath;
		my_bool enforce = 1;
		my_bool verify = 1;
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_ENFORCE, &enforce);
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &verify);
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_CA, verifiedPath.UTF8String);
		if ([mode isEqualToString: @"verify-ca"]) {
			// Chain-only verification.  Without this callback the connector would
			// also require the certificate name to match a non-loopback host.
			mysql_optionsv(_mysqlHandle, MARIADB_OPT_TLS_VERIFICATION_CALLBACK, MADMySQLVerifyCertificateChain);
		}
	} else if ([mode isEqualToString: @"require"]) {
		// VERIFY_SERVER_CERT enables the connector's pre-authentication check
		// that the server advertises TLS; the callback above then declines to
		// judge the certificate, which is what require promises.
		my_bool enforce = 1;
		my_bool verify = 1;
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_ENFORCE, &enforce);
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &verify);
		mysql_optionsv(_mysqlHandle, MARIADB_OPT_TLS_VERIFICATION_CALLBACK, MADMySQLAcceptAnyCertificate);
	} else if ([mode isEqualToString: @"prefer"]) {
		// Prefer asks for TLS and accepts a server that cannot provide it; an
		// invalid certificate may be tolerated because no identity was promised.
		my_bool enforce = 1;
		my_bool verify = 0;
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_ENFORCE, &enforce);
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &verify);
	} else {
		// allow / disable / plaintext stay in cleartext.  MariaDB is built with
		// DEFAULT_SSL_VERIFY_SERVER_CERT, which forces TLS on unless peer
		// verification is explicitly disabled; both options together are what
		// keep the connector from starting a handshake it was not asked for.
		my_bool enforce = 0;
		my_bool verify = 0;
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_ENFORCE, &enforce);
		mysql_options(_mysqlHandle, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &verify);
	}

	MYSQL *handle = mysql_real_connect(_mysqlHandle,
									   server.host.UTF8String,
									   server.user.UTF8String,
									   server.password.UTF8String,
									   server.schema.UTF8String,
									   server.port,
									   NULL,
									   server.flags);
	if (handle == NULL) {
		return NO;
	}
	// MariaDB's VERIFY_SERVER_CERT=0 suppresses the "SSL is required" error and
	// then clears CLIENT_SSL when the server does not advertise it, so a
	// successful connect is not by itself proof of encryption.  require,
	// verify-ca and verify-full must all see a negotiated cipher.
	const char *cipher = mysql_get_ssl_cipher(handle);
	if (MADDatabaseTransportModeEncrypts(mode) && (cipher == NULL || cipher[0] == '\0')) {
		self.transportFailureMessage =
			@"The MySQL server did not establish the required encrypted session: no SSL cipher was negotiated.";
		self.transportFailureIsUnsupported = NO;
#ifdef CR_SSL_CONNECTION_ERROR
		self.transportFailureCode = CR_SSL_CONNECTION_ERROR;
#endif
		_connected = NO;
		[self closeHandle];
		return NO;
	}
	_connected = YES;
	return YES;
}

- (NSError *)connectionFailureError {
	// A failed post-connect transport check closes the handle first, so neither
	// mysql_errno nor mysql_error may be read in that case.
	unsigned int code = self.handleClosed ? self.transportFailureCode : mysql_errno(_mysqlHandle);
	const char *message = self.handleClosed ? NULL : mysql_error(_mysqlHandle);
	NSString *description = self.transportFailureMessage;
	if (description.length == 0) {
		description = message != NULL ? [[NSString alloc] initWithUTF8String: message]
									  : @"MySQL connection failed.";
	}
	NSMutableDictionary *userInfo = [@{
		MADMySQLErrorNumberKey: @(code),
		MADMySQLHostnameKey: self.server.host ?: @"",
		MADMySQLSchemaKey: self.server.schema ?: @"",
		NSLocalizedDescriptionKey: description,
	} mutableCopy];
	if (self.transportFailureMessage.length > 0) {
		if (self.transportFailureIsUnsupported) {
			userInfo[MADDatabaseTransportUnsupportedErrorKey] = @YES;
		}
		userInfo[NSLocalizedFailureReasonErrorKey] = self.transportFailureMessage;
	}
	return [NSError errorWithDomain:MADMySQLConnectErrorDomain code:(NSInteger)code userInfo:userInfo];
}

#pragma mark -
#pragma mark State

- (void *)connection {
	return (void *)_mysqlHandle;
}

//  A prepared-statement failure is recorded before mysql_stmt_close clears the
//  connection handle's error fields, so the connection still reports the failure
//  the way the test and callers expect after the statement has been released.
- (void)recordStatementErrorNumber:(unsigned int)number message:(const char *)message {
	_recordedStatementErrorNumber = number;
	_recordedStatementErrorMessage = (number != 0 && message != NULL)
		? [[NSString alloc] initWithUTF8String:message]
		: nil;
}

- (unsigned int)errorNumber {
	if (_recordedStatementErrorNumber != 0) return _recordedStatementErrorNumber;
	return mysql_errno(_mysqlHandle);
}

- (const char *)errorText {
	if (_recordedStatementErrorMessage != nil) return _recordedStatementErrorMessage.UTF8String;
	return mysql_error(_mysqlHandle);
}

#pragma mark -
#pragma mark Transactions

- (void)enableTransactions {
	if (mysql_autocommit(_mysqlHandle, 0)) {
		[MADMySQLException raiseConnection:self withFormat:@"MySQL could not start a transaction: %s",
		 mysql_error(_mysqlHandle)];
	}
	self.transactionsEnabled = YES;
}

- (void)disableTransactions {
	if (mysql_autocommit(_mysqlHandle, 1)) {
		[MADMySQLException raiseConnection:self withFormat:@"MySQL could not end the transaction: %s",
		 mysql_error(_mysqlHandle)];
	}
	self.transactionsEnabled = NO;
}

- (void)commitTransaction {
	if (mysql_commit(_mysqlHandle)) {
		[MADMySQLCommitException raiseConnection:self withFormat:@"MySQL commit failed: %s",
		 mysql_error(_mysqlHandle)];
	}
}

- (void)rollbackTransaction {
	if (mysql_rollback(_mysqlHandle)) {
		[MADMySQLRollbackException raiseConnection:self withFormat:@"MySQL rollback failed: %s",
		 mysql_error(_mysqlHandle)];
	}
}

#pragma mark -
#pragma mark Session settings

- (void)enableStrictSql {
	const char *sql = "SET SESSION sql_mode = IF(LOCATE('STRICT_ALL_TABLES', @@sql_mode), "
					  "@@sql_mode, CONCAT(@@sql_mode, ',STRICT_ALL_TABLES'))";
	if (mysql_real_query(_mysqlHandle, sql, strlen(sql))) {
		[MADMySQLException raiseConnection:self withFormat:@"MySQL could not enable strict SQL mode: %s",
		 mysql_error(_mysqlHandle)];
	}
}

- (void)disableTriggers {
	const char *sql = "SET @DISABLE_TRIGGERS = 1";
	if (mysql_real_query(_mysqlHandle, sql, strlen(sql))) {
		[MADMySQLException raiseConnection:self withFormat:@"MySQL could not disable triggers: %s",
		 mysql_error(_mysqlHandle)];
	}
}

- (void)enableTriggers {
	const char *sql = "SET @DISABLE_TRIGGERS = NULL";
	if (mysql_real_query(_mysqlHandle, sql, strlen(sql))) {
		[MADMySQLException raiseConnection:self withFormat:@"MySQL could not enable triggers: %s",
		 mysql_error(_mysqlHandle)];
	}
}

- (void)startIdle {
	if (mysql_ping(_mysqlHandle)) {
		[MADMySQLException raiseConnection:self withFormat:@"MySQL ping failed: %s",
		 mysql_error(_mysqlHandle)];
	}
}

#pragma mark -
#pragma mark Cancellation

- (unsigned long)connectionIdentifier {
	if (_handleClosed || _mysqlHandle == NULL) return 0;
	return (unsigned long)mysql_thread_id(_mysqlHandle);
}

- (MADMySQLServer *)serverSnapshot {
	MADMySQLServer *source = self.server;
	if (source == nil) return nil;
	MADMySQLServer *copy = [[MADMySQLServer alloc] init];
	copy.host = source.host;
	copy.user = source.user;
	copy.password = source.password;
	copy.schema = source.schema;
	copy.port = source.port;
	copy.flags = source.flags;
	copy.connectionTimeout = source.connectionTimeout;
	copy.transportMode = source.transportMode;
	copy.transportServerName = source.transportServerName;
	copy.transportCAPath = source.transportCAPath;
	copy.transportCAContentSha256 = source.transportCAContentSha256;
	return copy;
}

- (BOOL)killQueryForThreadIdentifier:(unsigned long)threadIdentifier
							   error:(NSError * __autoreleasing *)error {
	if (_handleClosed || _mysqlHandle == NULL || threadIdentifier == 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADMySQLConnectErrorDomain code:2006 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"The cancellation connection is not usable.", @"Error when a MySQL cancellation connection has no usable session."),
			}];
		}
		return NO;
	}
	NSString *sql = [[NSString alloc] initWithFormat:@"KILL QUERY %lu", threadIdentifier];
	const char *utf8 = sql.UTF8String;
	if (mysql_real_query(_mysqlHandle, utf8, (unsigned long)strlen(utf8)) != 0) {
		unsigned int code = mysql_errno(_mysqlHandle);
		const char *message = mysql_error(_mysqlHandle);
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADMySQLConnectErrorDomain code:(NSInteger)code userInfo:@{
				NSLocalizedDescriptionKey : message != NULL ? [[NSString alloc] initWithUTF8String:message]
															: @"KILL QUERY failed.",
			}];
		}
		return NO;
	}
	return YES;
}

#pragma mark -
#pragma mark Escaping

- (NSString *)mysqlEscapeString:(NSString *)string {
	if (string == nil) {
		return nil;
	}
	const char *source = string.UTF8String;
	unsigned long sourceLength = strlen(source);
	// An escape can double every character.
	char *buffer = malloc(sourceLength * 2 + 1);
	if (buffer == NULL) {
		return nil;
	}
	unsigned long escapedLength = mysql_real_escape_string(_mysqlHandle, buffer, source, sourceLength);
	NSString *escaped = [[NSString alloc] initWithBytes:buffer length:escapedLength encoding:NSUTF8StringEncoding];
	free(buffer);
	return escaped;
}

@end
