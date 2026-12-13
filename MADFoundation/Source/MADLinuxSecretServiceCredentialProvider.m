//
//  MADLinuxSecretServiceCredentialProvider.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if defined(__linux__) && defined(MAD_HAVE_LIBSECRET)

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADLinuxSecretServiceCredentialProvider.h>

#import <Foundation/NSData.h>
#import <Foundation/NSException.h>

#include <libsecret/secret.h>

static NSString * const MADLinuxSecretLabel = @"MAD credential";
static NSString * const MADLinuxSchemaName = @"com.everydayapps.mad.credential";
static const NSUInteger MADLinuxMaximumEnvelopeBytes = 64 * 1024;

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
		userInfo[@"libsecretMessage"] = [[NSString alloc] initWithUTF8String: underlying->message ?: ""] ?: @"";
	}
	return [NSError errorWithDomain: MADCredentialProviderErrorDomain code: code userInfo: userInfo];
}

static NSString *MADLinuxReasonForGError(GError *error) {
	if (error == NULL) return @"provider_unavailable";
	if (error->message == NULL) return @"provider_failure";
	NSString *message = [[NSString alloc] initWithUTF8String: error->message] ?: @"";
	NSString *lower = message.lowercaseString;
	if ([lower containsString: @"locked"]) return @"store_locked";
	if ([lower containsString: @"dismiss"] || [lower containsString: @"cancel"]) return @"cancelled";
	if ([lower containsString: @"denied"] || [lower containsString: @"authoriz"]) return @"access_denied";
	if ([lower containsString: @"bus"] || [lower containsString: @"d-bus"] ||
		[lower containsString: @"connection"]) return @"no_session_bus";
	return @"provider_failure";
}

static SecretService *MADLinuxService(NSError **error) {
	GError *gerror = NULL;
	SecretService *service = secret_service_get_sync(SECRET_SERVICE_NONE, NULL, &gerror);
	if (service == NULL) {
		if (error) {
			*error = MADLinuxError(MADCredentialProviderErrorUnavailable,
								   MADLinuxReasonForGError(gerror),
								   @"The Secret Service is not available on this session.",
								   gerror);
		}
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

/// Search returns a list the caller frees with g_list_free_full(items, g_object_unref).
static GList *MADLinuxItems(SecretService *service,
							GHashTable *attributes,
							SecretSearchFlags flags,
							NSError **error) {
	GError *gerror = NULL;
	GList *items = secret_service_search_sync(service, MADLinuxSchema(), attributes,
											  flags, NULL, &gerror);
	if (gerror != NULL) {
		if (error) {
			*error = MADLinuxError(MADCredentialProviderErrorProviderFailure,
								   MADLinuxReasonForGError(gerror),
								   @"The Secret Service search failed.",
								   gerror);
		}
		g_error_free(gerror);
		if (items != NULL) g_list_free_full(items, g_object_unref);
		return NULL;
	}
	return items;
}

@implementation MADLinuxSecretServiceCredentialProvider

- (NSString *)providerName {
	return @"libsecret";
}

- (BOOL)isAvailable {
	NSError *error = nil;
	SecretService *service = MADLinuxService(&error);
	if (service == NULL) return NO;
	g_object_unref(service);
	return YES;
}

- (NSString *)unavailableReason {
	NSError *error = nil;
	SecretService *service = MADLinuxService(&error);
	if (service != NULL) {
		g_object_unref(service);
		return nil;
	}
	NSString *reason = error.userInfo[MADCredentialProviderReasonErrorKey];
	return [reason isKindOfClass: [NSString class]] ? reason : @"provider_unavailable";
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
			*error = MADLinuxError(MADCredentialProviderErrorSecretTooLarge, @"secret_too_large",
								   @"The credential envelope exceeds the provider limit.", NULL);
		}
		return NO;
	}
	SecretService *service = MADLinuxService(error);
	if (service == NULL) return NO;
	GError *gerror = NULL;
	SecretCollection *collection = secret_collection_for_alias_sync(
		service, SECRET_COLLECTION_DEFAULT, SECRET_COLLECTION_NONE, NULL, &gerror);
	if (collection == NULL) {
		if (error) {
			*error = MADLinuxError(MADCredentialProviderErrorProviderFailure,
								   MADLinuxReasonForGError(gerror),
								   @"The user's default credential collection is not available.",
								   gerror);
		}
		if (gerror != NULL) g_error_free(gerror);
		g_object_unref(service);
		return NO;
	}
	BOOL locked = secret_collection_get_locked(collection) != FALSE;
	g_object_unref(collection);
	if (locked) {
		if (error) {
			*error = MADLinuxError(MADCredentialProviderErrorInteractionNotAllowed, @"store_locked",
								   @"The credential collection is locked; unlock it in the desktop session and retry.",
								   NULL);
		}
		g_object_unref(service);
		return NO;
	}

	GHashTable *attributes = MADLinuxAttributes(profile);
	SecretValue *value = secret_value_new((const gchar *)envelope.bytes,
										  (gssize)envelope.length,
										  "application/octet-stream");
	gboolean stored = secret_service_store_sync(service, MADLinuxSchema(), attributes,
												SECRET_COLLECTION_DEFAULT, MADLinuxSecretLabel.UTF8String,
												value, NULL, &gerror);
	if (value != NULL) secret_value_unref(value);
	g_hash_table_unref(attributes);
	g_object_unref(service);
	if (!stored) {
		if (error) {
			*error = MADLinuxError(MADCredentialProviderErrorProviderFailure,
								   MADLinuxReasonForGError(gerror),
								   @"The Secret Service could not store the credential.",
								   gerror);
		}
		if (gerror != NULL) g_error_free(gerror);
		return NO;
	}
	return YES;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile
									error:(NSError **)error {
	if (profile == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"-[MADLinuxSecretServiceCredentialProvider secretForProfile:error:] received nil."];
	}
	SecretService *service = MADLinuxService(error);
	if (service == NULL) return nil;
	GHashTable *attributes = MADLinuxAttributes(profile);
	GList *items = MADLinuxItems(service, attributes, SECRET_SEARCH_LOAD_SECRETS, error);
	g_hash_table_unref(attributes);
	g_object_unref(service);
	if (items == NULL) {
		if (error && *error != nil) return nil;
		return nil;
	}
	if (g_list_length(items) != 1) {
		g_list_free_full(items, g_object_unref);
		if (error) {
			*error = MADLinuxError(MADCredentialProviderErrorIndeterminate, @"ambiguous_item",
								   @"More than one Secret Service item matches the profile version.", NULL);
		}
		return nil;
	}
	SecretItem *item = items->data;
	MADCredentialSecret *secret = nil;
	if (secret_item_get_locked(item)) {
		if (error) {
			*error = MADLinuxError(MADCredentialProviderErrorInteractionNotAllowed, @"store_locked",
								   @"The credential item is locked; unlock it in the desktop session and retry.", NULL);
		}
	} else {
		SecretValue *value = secret_item_get_secret(item);
		if (value == NULL) {
			if (error) {
				*error = MADLinuxError(MADCredentialProviderErrorProviderFailure, @"invalid_envelope",
									   @"The Secret Service item has no readable secret.", NULL);
			}
		} else {
			gsize length = 0;
			const gchar *bytes = secret_value_get(value, &length);
			if (bytes == NULL || length == 0 || length > MADLinuxMaximumEnvelopeBytes) {
				if (error) {
					*error = MADLinuxError(MADCredentialProviderErrorInvalidSecret, @"invalid_envelope",
										   @"The Secret Service item is not a valid MAD envelope.", NULL);
				}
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
	g_list_free_full(items, g_object_unref);
	return secret;
}

- (BOOL)deleteSecretForProfile:(MADCredentialProfile *)profile error:(NSError **)error {
	if (profile == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"-[MADLinuxSecretServiceCredentialProvider deleteSecretForProfile:error:] received nil."];
	}
	SecretService *service = MADLinuxService(error);
	if (service == NULL) return NO;
	GHashTable *attributes = MADLinuxAttributes(profile);
	GList *items = MADLinuxItems(service, attributes, SECRET_SEARCH_NONE, error);
	g_hash_table_unref(attributes);
	if (items == NULL) {
		g_object_unref(service);
		return error == NULL || *error == nil;
	}
	BOOL success = YES;
	for (GList *node = items; node != NULL; node = node->next) {
		GError *gerror = NULL;
		if (!secret_item_delete_sync(SECRET_ITEM(node->data), NULL, &gerror)) {
			success = NO;
			if (error && *error == nil) {
				*error = MADLinuxError(MADCredentialProviderErrorProviderFailure,
									   MADLinuxReasonForGError(gerror),
									   @"The Secret Service could not delete the credential.",
									   gerror);
			}
			if (gerror != NULL) g_error_free(gerror);
		}
	}
	g_list_free_full(items, g_object_unref);
	g_object_unref(service);
	return success;
}

- (BOOL)secretExistsForProfile:(MADCredentialProfile *)profile error:(NSError **)error {
	if (profile == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"-[MADLinuxSecretServiceCredentialProvider secretExistsForProfile:error:] received nil."];
	}
	SecretService *service = MADLinuxService(error);
	if (service == NULL) return NO;
	GHashTable *attributes = MADLinuxAttributes(profile);
	GList *items = MADLinuxItems(service, attributes, SECRET_SEARCH_NONE, error);
	g_hash_table_unref(attributes);
	g_object_unref(service);
	if (items == NULL) return NO;
	BOOL exists = NO;
	BOOL indeterminate = NO;
	for (GList *node = items; node != NULL; node = node->next) {
		SecretItem *item = node->data;
		if (secret_item_get_locked(item)) {
			indeterminate = YES;
			break;
		}
		exists = YES;
	}
	if (indeterminate) {
		if (error && *error == nil) {
			*error = MADLinuxError(MADCredentialProviderErrorIndeterminate, @"store_locked",
								   @"The credential item is locked; presence cannot be confirmed without unlocking.", NULL);
		}
		g_list_free_full(items, g_object_unref);
		return NO;
	}
	if (!exists && g_list_length(items) > 1) {
		if (error && *error == nil) {
			*error = MADLinuxError(MADCredentialProviderErrorIndeterminate, @"ambiguous_item",
								   @"More than one Secret Service item matches the profile version.", NULL);
		}
	}
	g_list_free_full(items, g_object_unref);
	return exists;
}

@end

#endif
