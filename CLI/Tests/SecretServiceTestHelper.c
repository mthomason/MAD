/*
 *  SecretServiceTestHelper.c
 *  mad tests
 *
 *  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
 *
 *  A small test-only D-Bus client/server for the Linux Secret Service
 *  lifecycle tests.  It inspects item metadata (never secret values), creates
 *  synthetic duplicate or unrelated test items, and can impersonate an
 *  unavailable/denying/stalling Secret Service on the private test bus.
 */

#include <gio/gio.h>
#include <glib.h>
#include <libsecret/secret.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define HELPER_MAX_ATTRS 32
#define HELPER_MAX_KEY 256
#define HELPER_MAX_VALUE 512

typedef struct {
	char *keys[HELPER_MAX_ATTRS];
	char *values[HELPER_MAX_ATTRS];
	int count;
} HelperAttrs;

static void helper_attrs_clear(HelperAttrs *attrs) {
	for (int i = 0; i < attrs->count; i++) {
		g_free(attrs->keys[i]);
		g_free(attrs->values[i]);
	}
	attrs->count = 0;
}

static void helper_attrs_add(HelperAttrs *attrs, const char *key, const char *value) {
	if (attrs->count >= HELPER_MAX_ATTRS || strlen(key) >= HELPER_MAX_KEY || strlen(value) >= HELPER_MAX_VALUE) {
		fprintf(stderr, "helper: too many or oversized attributes\n");
		exit(2);
	}
	attrs->keys[attrs->count] = g_strdup(key);
	attrs->values[attrs->count] = g_strdup(value);
	attrs->count++;
}

static gboolean helper_parse_attr(HelperAttrs *attrs, const char *argument) {
	const char *equals = strchr(argument, '=');
	if (equals == NULL || equals == argument) return FALSE;
	char *key = g_strndup(argument, (gsize)(equals - argument));
	helper_attrs_add(attrs, key, equals + 1);
	g_free(key);
	return TRUE;
}

static GDBusConnection *helper_session_bus(GError **error) {
	return g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, error);
}

static void helper_print_json_string(GString *out, const char *value) {
	g_string_append_c(out, '"');
	for (const unsigned char *p = (const unsigned char *)(value ? value : ""); *p; p++) {
		switch (*p) {
			case '"': g_string_append(out, "\\\""); break;
			case '\\': g_string_append(out, "\\\\"); break;
			case '\n': g_string_append(out, "\\n"); break;
			case '\r': g_string_append(out, "\\r"); break;
			case '\t': g_string_append(out, "\\t"); break;
			default:
				if (*p < 0x20) g_string_append_printf(out, "\\u%04x", *p);
				else g_string_append_c(out, (char)*p);
		}
	}
	g_string_append_c(out, '"');
}

static gint helper_compare_keys(gconstpointer left, gconstpointer right) {
	const char *a = *(const char * const *)left;
	const char *b = *(const char * const *)right;
	return g_strcmp0(a, b);
}

static int helper_dump(GDBusConnection *connection, HelperAttrs *attrs) {
	GError *error = NULL;
	GVariantBuilder query;
	g_variant_builder_init(&query, G_VARIANT_TYPE("a{ss}"));
	for (int i = 0; i < attrs->count; i++) {
		g_variant_builder_add(&query, "{ss}", attrs->keys[i], attrs->values[i]);
	}
	GVariant *reply = g_dbus_connection_call_sync(connection,
		"org.freedesktop.secrets", "/org/freedesktop/secrets",
		"org.freedesktop.Secret.Service", "SearchItems",
		g_variant_new("(@a{ss})", g_variant_builder_end(&query)),
		G_VARIANT_TYPE("(aoao)"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &error);
	if (reply == NULL) {
		fprintf(stderr, "helper: SearchItems failed: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		return 1;
	}
	GVariantIter *unlocked = NULL;
	GVariantIter *locked = NULL;
	g_variant_get(reply, "(aoao)", &unlocked, &locked);
	GString *out = g_string_new("{\"items\":[");
	gboolean first = TRUE;
	for (int pass = 0; pass < 2; pass++) {
		GVariantIter *iter = pass == 0 ? unlocked : locked;
		const char *path = NULL;
		while (iter != NULL && g_variant_iter_next(iter, "&o", &path)) {
			GError *itemError = NULL;
			GVariant *properties = g_dbus_connection_call_sync(connection,
				"org.freedesktop.secrets", path,
				"org.freedesktop.DBus.Properties", "GetAll",
				g_variant_new("(s)", "org.freedesktop.Secret.Item"),
				G_VARIANT_TYPE("(a{sv})"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &itemError);
			if (properties == NULL) {
				fprintf(stderr, "helper: GetAll failed for %s: %s\n", path,
						itemError ? itemError->message : "unknown");
				g_clear_error(&itemError);
				continue;
			}
			GVariantIter *propIter = NULL;
			g_variant_get(properties, "(a{sv})", &propIter);
			const char *propertyName = NULL;
			GVariant *propertyValue = NULL;
			char *labelCopy = g_strdup("");
			GPtrArray *keys = g_ptr_array_new_with_free_func(g_free);
			GHashTable *values = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
			gboolean itemLocked = pass == 1;
			while (g_variant_iter_next(propIter, "{&sv}", &propertyName, &propertyValue)) {
				if ((strcmp(propertyName, "Label") == 0 || strcmp(propertyName, "org.freedesktop.Secret.Item.Label") == 0)) {
					if (g_variant_is_of_type(propertyValue, G_VARIANT_TYPE_STRING)) {
						g_free(labelCopy);
						labelCopy = g_strdup(g_variant_get_string(propertyValue, NULL));
					}
				} else if ((strcmp(propertyName, "Attributes") == 0 || strcmp(propertyName, "org.freedesktop.Secret.Item.Attributes") == 0)) {
					if (g_variant_is_of_type(propertyValue, G_VARIANT_TYPE("a{ss}"))) {
						GVariantIter *attrIter = g_variant_iter_new(propertyValue);
						const char *key = NULL;
						const char *value = NULL;
						while (g_variant_iter_next(attrIter, "{&s&s}", &key, &value)) {
							g_ptr_array_add(keys, g_strdup(key));
							g_hash_table_replace(values, g_strdup(key), g_strdup(value));
						}
						g_variant_iter_free(attrIter);
					}
				} else if ((strcmp(propertyName, "Locked") == 0 || strcmp(propertyName, "org.freedesktop.Secret.Item.Locked") == 0)) {
					if (g_variant_is_of_type(propertyValue, G_VARIANT_TYPE_BOOLEAN)) {
						itemLocked = g_variant_get_boolean(propertyValue);
					}
				}
				g_variant_unref(propertyValue);
			}
			g_variant_iter_free(propIter);
			g_variant_unref(properties);
			if (!first) g_string_append_c(out, ',');
			first = FALSE;
			g_string_append(out, "{\"path\":");
			helper_print_json_string(out, path);
			g_string_append(out, ",\"label\":");
			helper_print_json_string(out, labelCopy);
			g_string_append_printf(out, ",\"locked\":%s,\"attributes\":{", itemLocked ? "true" : "false");
			g_ptr_array_sort(keys, helper_compare_keys);
			for (guint i = 0; i < keys->len; i++) {
				const char *key = g_ptr_array_index(keys, i);
				if (i > 0) g_string_append_c(out, ',');
				helper_print_json_string(out, key);
				g_string_append_c(out, ':');
				helper_print_json_string(out, g_hash_table_lookup(values, key));
			}
			g_string_append(out, "}}");
			g_free(labelCopy);
			g_ptr_array_free(keys, TRUE);
			g_hash_table_destroy(values);
		}
		g_variant_iter_free(iter);
	}
	g_variant_unref(reply);
	g_string_append(out, "]}\n");
	fputs(out->str, stdout);
	g_string_free(out, TRUE);
	return 0;
}

static const SecretSchema *helper_mad_schema(void) {
	static const SecretSchema schema = {
		.name = "com.everydayapps.mad.credential",
		.flags = SECRET_SCHEMA_NONE,
		.attributes = {
			{ "mad_profile", SECRET_SCHEMA_ATTRIBUTE_STRING },
			{ "mad_version", SECRET_SCHEMA_ATTRIBUTE_STRING },
			{ "mad_schema", SECRET_SCHEMA_ATTRIBUTE_STRING },
			{ NULL, 0 },
		},
	};
	return &schema;
}

static const SecretSchema *helper_marker_schema(void) {
	static const SecretSchema schema = {
		.name = "com.everydayapps.mad.test",
		.flags = SECRET_SCHEMA_NONE,
		.attributes = {
			{ "test_marker", SECRET_SCHEMA_ATTRIBUTE_STRING },
			{ NULL, 0 },
		},
	};
	return &schema;
}

static int helper_create_item(const char *label, HelperAttrs *attrs) {
	GError *error = NULL;
	SecretService *service = secret_service_get_sync(SECRET_SERVICE_NONE, NULL, &error);
	if (service == NULL) {
		fprintf(stderr, "helper: service unavailable: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		return 1;
	}
	SecretCollection *collection = secret_collection_for_alias_sync(
		service, SECRET_COLLECTION_DEFAULT, SECRET_COLLECTION_NONE, NULL, &error);
	if (collection == NULL) {
		fprintf(stderr, "helper: collection unavailable: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		g_object_unref(service);
		return 1;
	}
	const SecretSchema *schema = helper_marker_schema();
	for (int i = 0; i < attrs->count; i++) {
		if (strcmp(attrs->keys[i], "mad_profile") == 0) {
			schema = helper_mad_schema();
			break;
		}
	}
	GHashTable *attributes = g_hash_table_new(g_str_hash, g_str_equal);
	for (int i = 0; i < attrs->count; i++) {
		g_hash_table_insert(attributes, attrs->keys[i], attrs->values[i]);
	}
	static const char *placeholder = "mad-secret-service-test-placeholder";
	SecretValue *value = secret_value_new(placeholder, (gssize)strlen(placeholder), "text/plain");
	SecretItem *item = secret_item_create_sync(collection, schema, attributes, label, value,
											   SECRET_ITEM_CREATE_NONE, NULL, &error);
	if (value != NULL) secret_value_unref(value);
	g_hash_table_destroy(attributes);
	g_object_unref(collection);
	g_object_unref(service);
	if (item == NULL) {
		fprintf(stderr, "helper: CreateItem failed: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		return 1;
	}
	char *objectPath = g_strdup(g_dbus_proxy_get_object_path(G_DBUS_PROXY(item)));
	printf("%s\n", objectPath);
	g_free(objectPath);
	g_object_unref(item);
	return 0;
}

static int helper_delete_items(GDBusConnection *connection, HelperAttrs *attrs) {
	GError *error = NULL;
	GVariantBuilder query;
	g_variant_builder_init(&query, G_VARIANT_TYPE("a{ss}"));
	for (int i = 0; i < attrs->count; i++) {
		g_variant_builder_add(&query, "{ss}", attrs->keys[i], attrs->values[i]);
	}
	GVariant *reply = g_dbus_connection_call_sync(connection,
		"org.freedesktop.secrets", "/org/freedesktop/secrets",
		"org.freedesktop.Secret.Service", "SearchItems",
		g_variant_new("(@a{ss})", g_variant_builder_end(&query)),
		G_VARIANT_TYPE("(aoao)"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &error);
	if (reply == NULL) {
		fprintf(stderr, "helper: SearchItems failed: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		return 1;
	}
	GVariantIter *unlocked = NULL;
	GVariantIter *locked = NULL;
	g_variant_get(reply, "(aoao)", &unlocked, &locked);
	int deleted = 0;
	for (int pass = 0; pass < 2; pass++) {
		GVariantIter *iter = pass == 0 ? unlocked : locked;
		const char *path = NULL;
		while (iter != NULL && g_variant_iter_next(iter, "&o", &path)) {
			GError *deleteError = NULL;
			GVariant *deletedReply = g_dbus_connection_call_sync(connection,
				"org.freedesktop.secrets", path,
				"org.freedesktop.Secret.Item", "Delete",
				NULL, G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &deleteError);
			if (deletedReply != NULL) {
				deleted++;
				g_variant_unref(deletedReply);
			} else {
				fprintf(stderr, "helper: Delete failed: %s\n", deleteError ? deleteError->message : "unknown");
			}
			g_clear_error(&deleteError);
		}
		g_variant_iter_free(iter);
	}
	g_variant_unref(reply);
	printf("%d\n", deleted);
	return 0;
}

typedef struct {
	char *mode;
	GMainLoop *loop;
} HelperService;

static void helper_service_method_call(GDBusConnection *connection,
									   const char *sender,
									   const char *objectPath,
									   const char *interfaceName,
									   const char *methodName,
									   GVariant *parameters,
									   GDBusMethodInvocation *invocation,
									   gpointer userData) {
	(void)connection;
	(void)sender;
	(void)objectPath;
	(void)parameters;
	HelperService *service = (HelperService *)userData;
	if (strcmp(interfaceName, "org.freedesktop.DBus.Properties") == 0) {
		if (strcmp(methodName, "GetAll") == 0) {
			GVariantBuilder dictionary;
			g_variant_builder_init(&dictionary, G_VARIANT_TYPE("a{sv}"));
			const char *requestedInterface = NULL;
			g_variant_get(parameters, "(&s)", &requestedInterface);
			if (g_strcmp0(requestedInterface, "org.freedesktop.Secret.Service") == 0) {
				g_variant_builder_add(&dictionary, "{sv}", "Collections",
									  g_variant_new_array(G_VARIANT_TYPE_OBJECT_PATH, NULL, 0));
				g_variant_builder_add(&dictionary, "{sv}", "Session",
									  g_variant_new_object_path("/"));
			}
			g_dbus_method_invocation_return_value(invocation,
				g_variant_new("(@a{sv})", g_variant_builder_end(&dictionary)));
			return;
		}
		if (strcmp(methodName, "Get") == 0) {
			const char *requestedInterface = NULL;
			const char *propertyName = NULL;
			g_variant_get(parameters, "(&s&s)", &requestedInterface, &propertyName);
			if (g_strcmp0(requestedInterface, "org.freedesktop.Secret.Service") == 0 &&
				g_strcmp0(propertyName, "Collections") == 0) {
				g_dbus_method_invocation_return_value(invocation,
					g_variant_new("(v)", g_variant_new_array(G_VARIANT_TYPE_OBJECT_PATH, NULL, 0)));
				return;
			}
			if (g_strcmp0(requestedInterface, "org.freedesktop.Secret.Service") == 0 &&
				g_strcmp0(propertyName, "Session") == 0) {
				g_dbus_method_invocation_return_value(invocation,
					g_variant_new("(v)", g_variant_new_object_path("/")));
				return;
			}
			g_dbus_method_invocation_return_dbus_error(invocation,
				"org.freedesktop.DBus.Error.UnknownProperty", "unknown property");
			return;
		}
	}
	if (strcmp(service->mode, "deny") == 0) {
		g_dbus_method_invocation_return_dbus_error(invocation,
			"org.freedesktop.DBus.Error.AccessDenied", "synthetic access denial");
		return;
	}
	if (strcmp(service->mode, "cancel") == 0) {
		g_dbus_method_invocation_return_dbus_error(invocation,
			"org.freedesktop.DBus.Error.Failed", "Dismissed");
		return;
	}
	/* "timeout": hold the invocation; the provider's own deadline must fire. */
}

static void helper_fake_service_started(GObject *source,
										GAsyncResult *result,
										gpointer userData) {
	(void)source;
	HelperService *service = (HelperService *)userData;
	GError *error = NULL;
	GDBusConnection *connection = g_bus_get_finish(result, &error);
	if (connection == NULL) {
		fprintf(stderr, "helper: bus connection failed: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		exit(1);
	}
	static const char xml[] =
		"<node>"
		"<interface name='org.freedesktop.DBus.Properties'>"
		"<method name='Get'><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='v' direction='out'/></method>"
		"<method name='GetAll'><arg type='s' direction='in'/><arg type='a{sv}' direction='out'/></method>"
		"</interface>"
		"<interface name='org.freedesktop.Secret.Service'>"
		"<method name='SearchItems'><arg type='a{ss}' direction='in'/><arg type='ao' direction='out'/><arg type='ao' direction='out'/></method>"
		"<property name='Collections' type='ao' access='read'/>"
		"<property name='Session' type='o' access='read'/>"
		"</interface>"
		"</node>";
	GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(xml, &error);
	if (node == NULL) {
		fprintf(stderr, "helper: introspection failed: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		exit(1);
	}
	static const GDBusInterfaceVTable vtable = {
		helper_service_method_call, NULL, NULL, { 0 }
	};
	guint registration = g_dbus_connection_register_object(connection,
		"/org/freedesktop/secrets", node->interfaces[0], &vtable, service, NULL, &error);
	guint registration2 = 0;
	if (node->interfaces[1] != NULL) {
		registration2 = g_dbus_connection_register_object(connection,
			"/org/freedesktop/secrets", node->interfaces[1], &vtable, service, NULL, &error);
	}
	if (registration == 0 || registration2 == 0) {
		fprintf(stderr, "helper: register object failed: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		exit(1);
	}
	GVariant *reply = g_dbus_connection_call_sync(connection,
		"org.freedesktop.DBus", "/org/freedesktop/DBus",
		"org.freedesktop.DBus", "RequestName",
		g_variant_new("(su)", "org.freedesktop.secrets", 0),
		G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &error);
	if (reply == NULL) {
		fprintf(stderr, "helper: RequestName failed: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		exit(1);
	}
	guint32 response = 0;
	g_variant_get(reply, "(u)", &response);
	g_variant_unref(reply);
	if (response != 1) {
		fprintf(stderr, "helper: RequestName returned %u\n", response);
		exit(1);
	}
	printf("READY\n");
	fflush(stdout);
	g_main_loop_run(service->loop);
}

static int helper_fake_service(const char *mode) {
	HelperService service = { .mode = (char *)mode, .loop = g_main_loop_new(NULL, FALSE) };
	g_bus_get(G_BUS_TYPE_SESSION, NULL, helper_fake_service_started, &service);
	g_main_loop_run(service.loop);
	return 0;
}

int main(int argc, char **argv) {
	if (argc < 2) {
		fprintf(stderr, "usage: helper dump|create-item|delete-items|fake-service ...\n");
		return 2;
	}
	if (strcmp(argv[1], "fake-service") == 0) {
		if (argc != 4 || strcmp(argv[2], "--mode") != 0) {
			fprintf(stderr, "usage: helper fake-service --mode deny|timeout|cancel\n");
			return 2;
		}
		return helper_fake_service(argv[3]);
	}
	HelperAttrs attrs = {0};
	const char *label = "MAD credential";
	const char *action = argv[1];
	for (int i = 2; i < argc; i++) {
		if (strcmp(argv[i], "--attr") == 0 && i + 1 < argc) {
			if (!helper_parse_attr(&attrs, argv[++i])) {
				fprintf(stderr, "helper: malformed attribute\n");
				return 2;
			}
		} else if (strcmp(argv[i], "--profile") == 0 && i + 1 < argc) {
			helper_attrs_add(&attrs, "mad_profile", argv[++i]);
		} else if (strcmp(argv[i], "--label") == 0 && i + 1 < argc) {
			label = argv[++i];
		} else {
			fprintf(stderr, "helper: unknown option '%s'\n", argv[i]);
			return 2;
		}
	}
	GError *error = NULL;
	GDBusConnection *connection = helper_session_bus(&error);
	if (connection == NULL) {
		fprintf(stderr, "helper: no session bus: %s\n", error ? error->message : "unknown");
		g_clear_error(&error);
		return 1;
	}
	int result;
	if (strcmp(action, "dump") == 0) {
		result = helper_dump(connection, &attrs);
	} else if (strcmp(action, "create-item") == 0) {
		result = helper_create_item(label, &attrs);
	} else if (strcmp(action, "delete-items") == 0) {
		result = helper_delete_items(connection, &attrs);
	} else {
		fprintf(stderr, "helper: unknown action '%s'\n", action);
		result = 2;
	}
	helper_attrs_clear(&attrs);
	g_object_unref(connection);
	return result;
}
