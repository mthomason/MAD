//
//  MADLinuxSecretServiceCredentialProvider.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The Linux user credential provider: a versioned envelope in the user's
//  Secret Service collection, reached through libsecret.  Lookup attributes
//  carry only random profile/version identifiers, the schema namespace and
//  its version; the item label is generic.
//
//  Availability and every synchronous libsecret call are bounded by a
//  deadline.  A probe uses GDBus NameHasOwner without auto-start so an
//  absent provider is reported rather than activated as a side effect of a
//  headless status or read.  Non-interactive reads never request an unlock.
//

#if defined(__linux__) && defined(MAD_HAVE_LIBSECRET)

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADLinuxSecretServiceCredentialProvider.h>

#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSString.h>

#include <libsecret/secret.h>
#include <gio/gio.h>
#include <glib.h>
#include <stdlib.h>
#include <unistd.h>

static NSString * const MADLinuxSecretLabel = @"MAD credential";
static NSString * const MADLinuxSecretsBusName = @"org.freedesktop.secrets";
static const NSUInteger MADLinuxMaximumEnvelopeBytes = 64 * 1024;
static const gint64 MADLinuxDeadlineMicroseconds = 5 * G_USEC_PER_SEC;
static const guint MADLinuxBusCallTimeoutMilliseconds = 5000;

typedef struct {
	GCancellable *cancellable;
	GMutex mutex;
	GCond cond;
	gboolean finished;
	gint timedOut;
	gint64 deadline;
	GThread *watchdog;
} MADLinuxOperation;

static gpointer MADLinuxWatchdogMain(gpointer data) {
	MADLinuxOperation *operation = (MADLinuxOperation *)data;
	g_mutex_lock(&operation->mutex);
	while (!operation->finished) {
		gint64 now = g_get_monotonic_time();
		if (now >= operation->deadline) {
			g_atomic_int_set(&operation->timedOut, TRUE);
			GCancellable *cancellable = g_object_ref(operation->cancellable);
			g_mutex_unlock(&operation->mutex);
			g_cancellable_cancel(cancellable);
			g_object_unref(cancellable);
			return NULL;
		}
		g_cond_wait_until(&operation->cond, &operation->mutex, operation->deadline);
	}
	g_mutex_unlock(&operation->mutex);
	return NULL;
}

static void MADLinuxOperationBegin(MADLinuxOperation *operation) {
	operation->cancellable = g_cancellable_new();
	g_mutex_init(&operation->mutex);
	g_cond_init(&operation->cond);
	operation->finished = FALSE;
	g_atomic_int_set(&operation->timedOut, FALSE);
	operation->deadline = g_get_monotonic_time() + MADLinuxDeadlineMicroseconds;
	operation->watchdog = g_thread_new("mad-secret-deadline", MADLinuxWatchdogMain, operation);
}

static void MADLinuxOperationEnd(MADLinuxOperation *operation) {
	g_mutex_lock(&operation->mutex);
	operation->finished = TRUE;
	g_cond_signal(&operation->cond);
	g_mutex_unlock(&operation->mutex);
	(void)g_thread_join(operation->watchdog);
	operation->watchdog = NULL;
	g_object_unref(operation->cancellable);
	operation->cancellable = NULL;
	g_mutex_clear(&operation->mutex);
	g_cond_clear(&operation->cond);
}

static const SecretSchema *MADLinuxSchema(void) {
	static const SecretSchema schema = {
		(char *)"com.everydayapps.mad.credential",
		SECRET_SCHEMA_NONE,
		{
			{ "mad_profile", SECRET_SCHEMA_ATTRIBUTE_STRING },
			{ "mad_version", SECRET_SCHEMA_ATTRIBUTE_STRING },
			{ "mad_schema", SECRET_SCHEMA_ATTRIBUTE_STRING },
			{ NULL, 0 },
		},
	};
	return &schema;
}

static NSString *MADLinuxReasonForGError(GError *error, BOOL timedOut) {
	if (timedOut) return @"timeout";
	if (error == NULL) return @"provider_failure";
	if (error->domain == secret_error_get_quark()) {
		switch (error->code) {
			case SECRET_ERROR_IS_LOCKED:
				return @"store_locked";
			case SECRET_ERROR_NO_SUCH_OBJECT:
			case SECRET_ERROR_NO_MATCHING_ATTRIBUTE:
				return @"not_found";
			case SECRET_ERROR_PROTOCOL:
				break;
			default:
				break;
		}
	}
	if (error->domain == G_IO_ERROR) {
		switch (error->code) {
			case G_IO_ERROR_CANCELLED:
				return @"cancelled";
			case G_IO_ERROR_TIMED_OUT:
				return @"timeout";
			case G_IO_ERROR_PERMISSION_DENIED:
				return @"access_denied";
			case G_IO_ERROR_CLOSED:
			case G_IO_ERROR_CONNECTION_CLOSED:
			case G_IO_ERROR_NOT_CONNECTED:
			case G_IO_ERROR_CONNECTION_REFUSED:
			case G_IO_ERROR_HOST_NOT_FOUND:
			case G_IO_ERROR_HOST_UNREACHABLE:
			case G_IO_ERROR_NETWORK_UNREACHABLE:
			case G_IO_ERROR_NOT_FOUND:
				return @"no_session_bus";
			default:
				break;
		}
	}
	if (error->domain == G_DBUS_ERROR) {
		switch (error->code) {
			case G_DBUS_ERROR_ACCESS_DENIED:
			case G_DBUS_ERROR_AUTH_FAILED:
				return @"access_denied";
			case G_DBUS_ERROR_SERVICE_UNKNOWN:
			case G_DBUS_ERROR_NAME_HAS_NO_OWNER:
			case G_DBUS_ERROR_SPAWN_SERVICE_NOT_FOUND:
				return @"provider_absent";
			case G_DBUS_ERROR_TIMEOUT:
			case G_DBUS_ERROR_TIMED_OUT:
			case G_DBUS_ERROR_NO_REPLY:
				return @"timeout";
			case G_DBUS_ERROR_NO_SERVER:
			case G_DBUS_ERROR_DISCONNECTED:
			case G_DBUS_ERROR_NO_NETWORK:
				return @"no_session_bus";
			default:
				break;
		}
	}
	NSString *message = error->message != NULL
		? [[NSString alloc] initWithUTF8String: error->message] ?: @""
		: @"";
	NSString *lower = message.lowercaseString;
	if ([lower containsString: @"dismiss"] || [lower containsString: @"cancel"]) return @"cancelled";
	if ([lower containsString: @"accessdenied"] || [lower containsString: @"denied"] ||
		[lower containsString: @"not authoriz"] || [lower containsString: @"authoriz"]) return @"access_denied";
	if ([lower containsString: @"timed out"] || [lower containsString: @"timeout"] ||
		[lower containsString: @"deadline"]) return @"timeout";
	if ([lower containsString: @"locked"]) return @"store_locked";
	if ([lower containsString: @"not provided"] || [lower containsString: @"service unknown"] ||
		[lower containsString: @"no such name"] || [lower containsString: @"name has no owner"]) {
		return @"provider_absent";
	}
	if ([lower containsString: @"bus"] || [lower containsString: @"d-bus"] ||
		[lower containsString: @"connection"]) return @"no_session_bus";
	return @"provider_failure";
}

static MADCredentialProviderErrorCode MADLinuxCodeForReason(NSString *reason) {
	if ([reason isEqualToString: @"no_session_bus"] ||
		[reason isEqualToString: @"provider_absent"] ||
		[reason isEqualToString: @"provider_unavailable"]) {
		return MADCredentialProviderErrorUnavailable;
	}
	if ([reason isEqualToString: @"store_locked"]) {
		return MADCredentialProviderErrorInteractionNotAllowed;
	}
	if ([reason isEqualToString: @"access_denied"]) {
		return MADCredentialProviderErrorDenied;
	}
	if ([reason isEqualToString: @"secret_too_large"]) {
		return MADCredentialProviderErrorSecretTooLarge;
	}
	if ([reason isEqualToString: @"invalid_envelope"]) {
		return MADCredentialProviderErrorInvalidSecret;
	}
	if ([reason isEqualToString: @"ambiguous_item"]) {
		return MADCredentialProviderErrorIndeterminate;
	}
	return MADCredentialProviderErrorProviderFailure;
}

static NSString *MADLinuxMessageForReason(NSString *reason) {
	if ([reason isEqualToString: @"no_session_bus"]) {
		return @"No D-Bus session bus is available for the Secret Service credential store.";
	}
	if ([reason isEqualToString: @"provider_absent"]) {
		return @"No Secret Service provider is running on the session bus.";
	}
	if ([reason isEqualToString: @"store_locked"]) {
		return @"The credential collection is locked; unlock it in the desktop session and retry.";
	}
	if ([reason isEqualToString: @"access_denied"]) {
		return @"The Secret Service denied access to the credential.";
	}
	if ([reason isEqualToString: @"cancelled"]) {
		return @"The Secret Service request was cancelled.";
	}
	if ([reason isEqualToString: @"timeout"]) {
		return @"The Secret Service did not respond before the deadline.";
	}
	if ([reason isEqualToString: @"ambiguous_item"]) {
		return @"More than one Secret Service item matches the profile version.";
	}
	if ([reason isEqualToString: @"invalid_envelope"]) {
		return @"The Secret Service item is not a valid MAD credential envelope.";
	}
	if ([reason isEqualToString: @"secret_too_large"]) {
		return @"The credential envelope exceeds the provider limit.";
	}
	if ([reason isEqualToString: @"not_found"]) {
		return @"The Secret Service item does not exist.";
	}
	return @"The Secret Service request failed.";
}

static NSError *MADLinuxError(MADCredentialProviderErrorCode code,
							  NSString *reason,
							  NSString *message,
							  GError *underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (reason.length > 0) userInfo[MADCredentialProviderReasonErrorKey] = reason;
	if (underlying != NULL) {
		userInfo[@"libsecretDomain"] = @(underlying->domain);
		userInfo[@"libsecretCode"] = @(underlying->code);
		userInfo[@"libsecretMessage"] = underlying->message != NULL
			? [[NSString alloc] initWithUTF8String: underlying->message] ?: @""
			: @"";
	}
	return [NSError errorWithDomain: MADCredentialProviderErrorDomain code: code userInfo: userInfo];
}

static NSError *MADLinuxErrorForReason(NSString *reason, GError *underlying) {
	return MADLinuxError(MADLinuxCodeForReason(reason), reason,
						 MADLinuxMessageForReason(reason), underlying);
}

static NSString *MADLinuxSessionBusAddress(void) {
	const char *address = getenv("DBUS_SESSION_BUS_ADDRESS");
	if (address != NULL && address[0] != '\0') {
		NSString *value = [NSString stringWithUTF8String: address];
		if (value == nil || [value hasPrefix: @"autolaunch:"]) return nil;
		return value;
	}
	// A systemd user session may publish the socket without setting the
	// variable.  Use it only when it exists; never ask D-Bus to autolaunch.
	const char *runtime = getenv("XDG_RUNTIME_DIR");
	if (runtime != NULL && runtime[0] != '\0') {
		NSString *path = [NSString stringWithFormat: @"%s/bus", runtime];
		if (access(path.fileSystemRepresentation, F_OK) == 0) {
			return [NSString stringWithFormat: @"unix:path=%@", path];
		}
	}
	return nil;
}

/// Probes for a live session bus and an owner of org.freedesktop.secrets
/// without auto-starting a provider.  Returns YES when the service is present.
static BOOL MADLinuxProbeService(MADLinuxOperation *operation,
								 NSString **reasonOut,
								 NSError **error) {
	NSString *address = MADLinuxSessionBusAddress();
	if (address == nil) {
		if (reasonOut) *reasonOut = @"no_session_bus";
		if (error) *error = MADLinuxErrorForReason(@"no_session_bus", NULL);
		return NO;
	}
	GError *gerror = NULL;
	GDBusConnection *connection = g_dbus_connection_new_for_address_sync(
		address.UTF8String,
		G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
		NULL, operation->cancellable, &gerror);
	if (connection == NULL) {
		NSString *reason = g_atomic_int_get(&operation->timedOut)
			? @"timeout"
			: MADLinuxReasonForGError(gerror, FALSE);
		if (![reason isEqualToString: @"access_denied"] &&
			![reason isEqualToString: @"cancelled"] &&
			![reason isEqualToString: @"timeout"]) {
			reason = @"no_session_bus";
		}
		if (reasonOut) *reasonOut = reason;
		if (error) *error = MADLinuxErrorForReason(reason, gerror);
		if (gerror != NULL) g_error_free(gerror);
		return NO;
	}
	GVariant *reply = g_dbus_connection_call_sync(
		connection,
		"org.freedesktop.DBus",
		"/org/freedesktop/DBus",
		"org.freedesktop.DBus",
		"NameHasOwner",
		g_variant_new("(s)", MADLinuxSecretsBusName.UTF8String),
		G_VARIANT_TYPE("(b)"),
		G_DBUS_CALL_FLAGS_NONE,
		MADLinuxBusCallTimeoutMilliseconds,
		operation->cancellable,
		&gerror);
	g_object_unref(connection);
	if (reply == NULL) {
		NSString *reason = g_atomic_int_get(&operation->timedOut)
			? @"timeout"
			: MADLinuxReasonForGError(gerror, FALSE);
		if ([reason isEqualToString: @"not_found"]) reason = @"no_session_bus";
		if (reasonOut) *reasonOut = reason;
		if (error) *error = MADLinuxErrorForReason(reason, gerror);
		if (gerror != NULL) g_error_free(gerror);
		return NO;
	}
	gboolean owned = FALSE;
	g_variant_get(reply, "(b)", &owned);
	g_variant_unref(reply);
	if (!owned) {
		if (reasonOut) *reasonOut = @"provider_absent";
		if (error) *error = MADLinuxErrorForReason(@"provider_absent", NULL);
		return NO;
	}
	return YES;
}

static SecretService *MADLinuxService(MADLinuxOperation *operation, NSError **error) {
	NSString *reason = nil;
	NSError *probeError = nil;
	if (!MADLinuxProbeService(operation, &reason, &probeError)) {
		if (error) *error = probeError;
		return NULL;
	}
	GError *gerror = NULL;
	SecretService *service = secret_service_get_sync(SECRET_SERVICE_NONE,
													 operation->cancellable, &gerror);
	if (service == NULL) {
		NSString *serviceReason = g_atomic_int_get(&operation->timedOut)
			? @"timeout"
			: MADLinuxReasonForGError(gerror, FALSE);
		if (error) *error = MADLinuxErrorForReason(serviceReason, gerror);
		if (gerror != NULL) g_error_free(gerror);
		return NULL;
	}
	return service;
}

static GHashTable *MADLinuxAttributes(MADCredentialProfile *profile) {
	return secret_attributes_build(MADLinuxSchema(),
								   "mad_profile", profile.identifier.UTF8String,
								   "mad_version", profile.versionId.UTF8String,
								   "mad_schema", "1",
								   NULL);
}

static BOOL MADLinuxSearch(MADLinuxOperation *operation,
						   SecretService *service,
						   GHashTable *attributes,
						   SecretSearchFlags flags,
						   GList **itemsOut,
						   NSError **error) {
	GError *gerror = NULL;
	GList *items = secret_service_search_sync(service, MADLinuxSchema(), attributes,
											  flags, operation->cancellable, &gerror);
	if (gerror != NULL) {
		NSString *reason = g_atomic_int_get(&operation->timedOut)
			? @"timeout"
			: MADLinuxReasonForGError(gerror, FALSE);
		if (error) *error = MADLinuxErrorForReason(reason, gerror);
		g_error_free(gerror);
		if (items != NULL) g_list_free_full(items, g_object_unref);
		return NO;
	}
	if (itemsOut) *itemsOut = items;
	else if (items != NULL) g_list_free_full(items, g_object_unref);
	return YES;
}

@interface MADLinuxSecretServiceCredentialProvider ()
@property (nonatomic) BOOL availabilityProbed;
@property (nonatomic) BOOL probeSucceeded;
@property (nonatomic, copy, nullable) NSString *probeReason;
@end

@implementation MADLinuxSecretServiceCredentialProvider

- (NSString *)providerName {
	return @"libsecret";
}

- (BOOL)isAvailable {
	@synchronized(self) {
		if (!self.availabilityProbed) {
			MADLinuxOperation operation;
			MADLinuxOperationBegin(&operation);
			NSString *reason = nil;
			BOOL probe = MADLinuxProbeService(&operation, &reason, NULL);
			MADLinuxOperationEnd(&operation);
			self.availabilityProbed = YES;
			self.probeSucceeded = probe;
			self.probeReason = probe ? nil : (reason ?: @"provider_unavailable");
		}
		return self.probeSucceeded;
	}
}

- (NSString *)unavailableReason {
	[self isAvailable];
	return self.probeSucceeded ? nil : self.probeReason;
}

- (NSDictionary<NSString *, id> *)capabilities {
	return @{
		MADCredentialProviderCapabilitySilentReads : @YES,
		MADCredentialProviderCapabilityNative : @YES,
		MADCredentialProviderCapabilityScope : @"user",
	};
}

- (BOOL)storeSecret:(MADCredentialSecret *)secret
		 forProfile:(MADCredentialProfile *)profile
			  error:(NSError **)error {
	if (secret == nil || profile == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"-[MADLinuxSecretServiceCredentialProvider storeSecret:forProfile:error:] received nil."];
	}
	if (!MADCredentialSecretMatchesProfile(secret, profile, error)) return NO;
	NSData *envelope = [secret envelopeDataWithError: error];
	if (envelope == nil) return NO;
	if (envelope.length > MADLinuxMaximumEnvelopeBytes) {
		if (error) {
			*error = MADLinuxErrorForReason(@"secret_too_large", NULL);
		}
		return NO;
	}
	MADLinuxOperation operation;
	MADLinuxOperationBegin(&operation);
	NSError *localError = nil;
	SecretService *service = MADLinuxService(&operation, &localError);
	if (service == NULL) {
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return NO;
	}
	GError *gerror = NULL;
	SecretCollection *collection = secret_collection_for_alias_sync(
		service, SECRET_COLLECTION_DEFAULT, SECRET_COLLECTION_NONE,
		operation.cancellable, &gerror);
	if (collection == NULL) {
		NSString *reason = g_atomic_int_get(&operation.timedOut)
			? @"timeout"
			: MADLinuxReasonForGError(gerror, FALSE);
		localError = MADLinuxErrorForReason(reason, gerror);
		if (gerror != NULL) g_error_free(gerror);
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return NO;
	}
	BOOL locked = secret_collection_get_locked(collection) != FALSE;
	g_object_unref(collection);
	if (locked) {
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		if (error) *error = MADLinuxErrorForReason(@"store_locked", NULL);
		return NO;
	}

	GHashTable *attributes = MADLinuxAttributes(profile);
	SecretValue *value = secret_value_new((const gchar *)envelope.bytes,
										  (gssize)envelope.length,
										  "application/octet-stream");
	gboolean stored = secret_service_store_sync(service, MADLinuxSchema(), attributes,
												SECRET_COLLECTION_DEFAULT, MADLinuxSecretLabel.UTF8String,
												value, operation.cancellable, &gerror);
	if (value != NULL) secret_value_unref(value);
	g_hash_table_unref(attributes);
	g_object_unref(service);
	if (!stored) {
		NSString *reason = g_atomic_int_get(&operation.timedOut)
			? @"timeout"
			: MADLinuxReasonForGError(gerror, FALSE);
		localError = MADLinuxErrorForReason(reason, gerror);
		if (gerror != NULL) g_error_free(gerror);
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return NO;
	}
	MADLinuxOperationEnd(&operation);
	return YES;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile
									error:(NSError **)error {
	if (profile == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"-[MADLinuxSecretServiceCredentialProvider secretForProfile:error:] received nil."];
	}
	MADLinuxOperation operation;
	MADLinuxOperationBegin(&operation);
	NSError *localError = nil;
	SecretService *service = MADLinuxService(&operation, &localError);
	if (service == NULL) {
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return nil;
	}
	GHashTable *attributes = MADLinuxAttributes(profile);
	GList *items = NULL;
	BOOL searched = MADLinuxSearch(&operation, service, attributes, SECRET_SEARCH_ALL,
								   &items, &localError);
	g_hash_table_unref(attributes);
	if (!searched) {
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return nil;
	}
	guint count = g_list_length(items);
	if (count == 0) {
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		return nil;
	}
	if (count > 1) {
		g_list_free_full(items, g_object_unref);
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		if (error) *error = MADLinuxErrorForReason(@"ambiguous_item", NULL);
		return nil;
	}
	SecretItem *item = items->data;
	MADCredentialSecret *secret = nil;
	if (secret_item_get_locked(item)) {
		localError = MADLinuxErrorForReason(@"store_locked", NULL);
	} else {
		GError *gerror = NULL;
		if (!secret_item_load_secret_sync(item, operation.cancellable, &gerror)) {
			NSString *reason = g_atomic_int_get(&operation.timedOut)
				? @"timeout"
				: MADLinuxReasonForGError(gerror, FALSE);
			localError = MADLinuxErrorForReason(reason, gerror);
			if (gerror != NULL) g_error_free(gerror);
		} else {
			SecretValue *value = secret_item_get_secret(item);
			if (value == NULL) {
				localError = MADLinuxError(MADCredentialProviderErrorProviderFailure,
										   @"invalid_envelope",
										   MADLinuxMessageForReason(@"invalid_envelope"), NULL);
			} else {
				gsize length = 0;
				const gchar *bytes = secret_value_get(value, &length);
				if (bytes == NULL || length == 0 || length > MADLinuxMaximumEnvelopeBytes) {
					localError = MADLinuxError(MADCredentialProviderErrorInvalidSecret,
											   @"invalid_envelope",
											   MADLinuxMessageForReason(@"invalid_envelope"), NULL);
				} else {
					NSData *data = [NSData dataWithBytes: bytes length: length];
					secret = [MADCredentialSecret secretWithEnvelopeData: data error: error];
					if (secret != nil && !MADCredentialSecretMatchesProfile(secret, profile, error)) {
						secret = nil;
					}
				}
				secret_value_unref(value);
			}
		}
	}
	g_list_free_full(items, g_object_unref);
	g_object_unref(service);
	MADLinuxOperationEnd(&operation);
	if (secret == nil && error && *error == nil) {
		*error = localError ?: MADLinuxErrorForReason(@"provider_failure", NULL);
	}
	return secret;
}

- (BOOL)deleteSecretForProfile:(MADCredentialProfile *)profile error:(NSError **)error {
	if (profile == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"-[MADLinuxSecretServiceCredentialProvider deleteSecretForProfile:error:] received nil."];
	}
	MADLinuxOperation operation;
	MADLinuxOperationBegin(&operation);
	NSError *localError = nil;
	SecretService *service = MADLinuxService(&operation, &localError);
	if (service == NULL) {
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return NO;
	}
	GHashTable *attributes = MADLinuxAttributes(profile);
	GList *items = NULL;
	BOOL searched = MADLinuxSearch(&operation, service, attributes, SECRET_SEARCH_ALL,
								   &items, &localError);
	g_hash_table_unref(attributes);
	if (!searched) {
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return NO;
	}
	if (items == NULL) {
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		return YES;
	}
	BOOL locked = NO;
	for (GList *node = items; node != NULL; node = node->next) {
		if (secret_item_get_locked(SECRET_ITEM(node->data))) {
			locked = YES;
			break;
		}
	}
	if (locked) {
		g_list_free_full(items, g_object_unref);
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		if (error) *error = MADLinuxErrorForReason(@"store_locked", NULL);
		return NO;
	}
	BOOL success = YES;
	for (GList *node = items; node != NULL; node = node->next) {
		GError *gerror = NULL;
		if (!secret_item_delete_sync(SECRET_ITEM(node->data), operation.cancellable, &gerror)) {
			NSString *reason = g_atomic_int_get(&operation.timedOut)
				? @"timeout"
				: MADLinuxReasonForGError(gerror, FALSE);
			localError = MADLinuxErrorForReason(reason, gerror);
			if (gerror != NULL) g_error_free(gerror);
			success = NO;
			break;
		}
	}
	g_list_free_full(items, g_object_unref);
	g_object_unref(service);
	MADLinuxOperationEnd(&operation);
	if (!success && error) *error = localError;
	return success;
}

- (BOOL)secretExistsForProfile:(MADCredentialProfile *)profile error:(NSError **)error {
	if (profile == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"-[MADLinuxSecretServiceCredentialProvider secretExistsForProfile:error:] received nil."];
	}
	MADLinuxOperation operation;
	MADLinuxOperationBegin(&operation);
	NSError *localError = nil;
	SecretService *service = MADLinuxService(&operation, &localError);
	if (service == NULL) {
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return NO;
	}
	GHashTable *attributes = MADLinuxAttributes(profile);
	GList *items = NULL;
	BOOL searched = MADLinuxSearch(&operation, service, attributes, SECRET_SEARCH_ALL,
								   &items, &localError);
	g_hash_table_unref(attributes);
	if (!searched) {
		if ([localError.userInfo[MADCredentialProviderReasonErrorKey] isEqual: @"store_locked"]) {
			localError = MADLinuxError(MADCredentialProviderErrorIndeterminate, @"store_locked",
									   MADLinuxMessageForReason(@"store_locked"), NULL);
		}
		g_object_unref(service);
		MADLinuxOperationEnd(&operation);
		if (error) *error = localError;
		return NO;
	}
	guint count = g_list_length(items);
	BOOL exists = NO;
	if (count > 1) {
		localError = MADLinuxError(MADCredentialProviderErrorIndeterminate, @"ambiguous_item",
								   MADLinuxMessageForReason(@"ambiguous_item"), NULL);
	} else if (count == 1) {
		SecretItem *item = items->data;
		if (secret_item_get_locked(item)) {
			localError = MADLinuxError(MADCredentialProviderErrorIndeterminate, @"store_locked",
									   MADLinuxMessageForReason(@"store_locked"), NULL);
		} else {
			exists = YES;
		}
	}
	if (items != NULL) g_list_free_full(items, g_object_unref);
	g_object_unref(service);
	MADLinuxOperationEnd(&operation);
	if (!exists && localError != nil && error) *error = localError;
	return exists;
}

@end

#endif
