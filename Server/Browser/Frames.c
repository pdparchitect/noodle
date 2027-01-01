// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include <wpe/webkit-web-process-extension.h>

// Frame handles live only in WebKit's web process. Give each document a fresh name, scoped to its page.
// Neither the names nor the channel for running a script are exposed to the website.
typedef struct {
    WebKitWebPage *page; // weak
    WebKitFrame *frame; // weak
    char *name;
} Document;

static WebKitScriptWorld *control;

static void announce(Document *document, const char *uri) {
    WebKitUserMessage *message = webkit_user_message_new("frame", g_variant_new("(ssb)", document->name, uri ? uri : "", uri != NULL));
    webkit_web_page_send_message_to_view(document->page, message, NULL, NULL, NULL);
}

static void visible(gboolean shown, Document *document) {
    if (document->frame && g_object_get_data(G_OBJECT(document->frame), "active") == document)
        g_object_set_data(G_OBJECT(document->frame), "active", NULL);
    if (!document->page) return;
    GHashTable *frames = g_object_get_data(G_OBJECT(document->page), "frames");
    if (document->name) {
        g_hash_table_remove(frames, document->name);
        announce(document, NULL);
        g_clear_pointer(&document->name, g_free);
    }
    if (shown && document->frame) {
        // Navigation can replace a window even when no pagehide event was delivered.
        Document *previous = g_object_get_data(G_OBJECT(document->frame), "active");
        if (previous) visible(FALSE, previous);
        g_object_set_data(G_OBJECT(document->frame), "active", document);
        document->name = g_uuid_string_random();
        g_hash_table_insert(frames, document->name, document);
        const char *uri = webkit_frame_get_uri(document->frame);
        announce(document, uri ? uri : "");
    }
}

static void removed(gpointer data) {
    Document *document = data;
    visible(FALSE, document);
    if (document->page) g_object_remove_weak_pointer(G_OBJECT(document->page), (gpointer *)&document->page);
    if (document->frame) g_object_remove_weak_pointer(G_OBJECT(document->frame), (gpointer *)&document->frame);
    g_free(document->name);
    g_free(document);
}

static void ready(WebKitScriptWorld *world, WebKitWebPage *page, WebKitFrame *frame, gpointer unused) {
    if (webkit_frame_is_main_frame(frame)) return;
    Document *document = g_new0(Document, 1);
    document->page = page;
    document->frame = frame;
    g_object_add_weak_pointer(G_OBJECT(page), (gpointer *)&document->page);
    g_object_add_weak_pointer(G_OBJECT(frame), (gpointer *)&document->frame);
    // A frame may stay alive after removal, and WebKit can restore a cached document without clearing its window.
    g_autoptr(JSCContext) context = webkit_frame_get_js_context_for_script_world(frame, control);
    g_autoptr(JSCValue) watch = jsc_context_evaluate(context,
        "show => { addEventListener('pagehide', e => { if (e.isTrusted) show(false) }, true);"
        " addEventListener('pageshow', e => { if (e.isTrusted && e.persisted) show(true) }, true) }", -1);
    g_autoptr(JSCValue) show = jsc_value_new_function(context, NULL, G_CALLBACK(visible), document, removed,
                                                     G_TYPE_NONE, 1, G_TYPE_BOOLEAN);
    g_autoptr(JSCValue) ignored = jsc_value_function_call(watch, JSC_TYPE_VALUE, show, G_TYPE_NONE);
    visible(TRUE, document);
}

static void reply(WebKitUserMessage *message, const char *json, const char *error) {
    webkit_user_message_send_reply(message, webkit_user_message_new(error ? "error" : "result",
                                   g_variant_new_string(error ? error : json ? json : "null")));
}

// A promise may outlive the frame, or the page may call its callback more than once.
static void finish(gboolean success, JSCValue *value, WebKitUserMessage **pending) {
    g_autoptr(WebKitUserMessage) message = g_steal_pointer(pending);
    if (!message) return;
    g_autofree char *json = success && !jsc_value_is_undefined(value) ? jsc_value_to_json(value, 0) : NULL;
    g_autofree char *error = success ? NULL : jsc_value_to_string(value);
    reply(message, json, error);
}

static void release(gpointer data) {
    WebKitUserMessage **pending = data;
    g_clear_object(pending);
    g_free(pending);
}

static gboolean evaluate(WebKitWebPage *page, WebKitUserMessage *message, GHashTable *frames) {
    if (!g_str_equal(webkit_user_message_get_name(message), "evaluate")) return FALSE;
    const char *name, *body;
    gboolean isolated;
    g_variant_get(webkit_user_message_get_parameters(message), "(&s&sb)", &name, &body, &isolated);
    Document *document = g_hash_table_lookup(frames, name);
    WebKitFrame *frame = document ? document->frame : NULL;
    if (!frame) {
        reply(message, NULL, "Frame is no longer available. Inspect the page again.");
        return TRUE;
    }
    g_autoptr(JSCContext) context = isolated ? webkit_frame_get_js_context_for_script_world(frame, control)
                                            : webkit_frame_get_js_context(frame);
    g_autofree char *source = g_strdup_printf(
        "(run => async done => { try { done(true, await run()) } catch (error) { done(false, String(error)) } })"
        "(async () => {\n%s\n})", body);
    g_autoptr(JSCValue) run = jsc_context_evaluate(context, source, -1);
    WebKitUserMessage **pending = g_new(WebKitUserMessage *, 1);
    *pending = g_object_ref(message);
    g_autoptr(JSCValue) done = jsc_value_new_function(context, NULL, G_CALLBACK(finish), pending, release,
                                                     G_TYPE_NONE, 2, G_TYPE_BOOLEAN, JSC_TYPE_VALUE);
    if (jsc_value_is_function(run)) {
        g_autoptr(JSCValue) promise = jsc_value_function_call(run, JSC_TYPE_VALUE, done, G_TYPE_NONE);
    }
    JSCException *error = jsc_context_get_exception(context);
    if (error) {
        if (*pending) reply(*pending, NULL, jsc_exception_get_message(error));
        g_clear_object(pending);
        jsc_context_clear_exception(context);
    }
    return TRUE;
}

static void created(WebKitWebProcessExtension *extension, WebKitWebPage *page, gpointer unused) {
    GHashTable *frames = g_hash_table_new(g_str_hash, g_str_equal);
    g_object_set_data_full(G_OBJECT(page), "frames", frames, (GDestroyNotify)g_hash_table_unref);
    g_signal_connect(page, "user-message-received", G_CALLBACK(evaluate), frames);
}

G_MODULE_EXPORT void webkit_web_process_extension_initialize_with_user_data(WebKitWebProcessExtension *extension,
                                                                           const GVariant *data) {
    // Reaching the extension means the process has finished setting up its filesystem.
    if (data) {
        WebKitUserMessage *message = webkit_user_message_new("noodle-process-ready", (GVariant *)data);
        webkit_web_process_extension_send_message_to_context(extension, message, NULL, NULL, NULL);
    }
    control = webkit_script_world_new_with_name("NoodleBrowserControl");
    g_signal_connect(extension, "page-created", G_CALLBACK(created), NULL);
    g_signal_connect(webkit_script_world_get_default(), "window-object-cleared", G_CALLBACK(ready), NULL);
}
