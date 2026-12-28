// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "CNAppletWPE.h"

#include <libsoup/soup.h>
#include <string.h>
#include <wpe/headless/wpe-headless.h>
#include <wpe/webkit.h>

struct NAPage {
    WebKitWebView *view;
    NACallbacks callbacks;
    void *context;
    char *rules;
    char *filter_store;
};

// WebKit's thread runs GLib's default main loop, and WebKit takes it for its main thread, as the first to call it.
static GMainContext *main_context;
// Kept for the life of the process. WebKit's default one is disposed by an exit handler, on whichever thread exits,
// which WebKit refuses as not its own.
static WebKitWebContext *web_context;

typedef struct {
    GMutex lock;
    GCond done;
    gboolean finished;
    GSourceFunc work;
    gpointer data;
} Sync;

static gboolean run_sync(gpointer data) {
    Sync *sync = data;
    sync->work(sync->data);
    g_mutex_lock(&sync->lock);
    sync->finished = TRUE;
    g_cond_signal(&sync->done);
    g_mutex_unlock(&sync->lock);
    return G_SOURCE_REMOVE;
}

// Runs `work` on WebKit's thread and waits for it.
static void on_thread_sync(GSourceFunc work, gpointer data) {
    Sync sync = {.work = work, .data = data};
    g_mutex_init(&sync.lock);
    g_cond_init(&sync.done);
    g_main_context_invoke(main_context, run_sync, &sync);
    g_mutex_lock(&sync.lock);
    while (!sync.finished) g_cond_wait(&sync.done, &sync.lock);
    g_mutex_unlock(&sync.lock);
    g_mutex_clear(&sync.lock);
    g_cond_clear(&sync.done);
}

static void on_thread(GSourceFunc work, gpointer data) {
    g_main_context_invoke_full(main_context, G_PRIORITY_DEFAULT, work, data, NULL);
}

// MARK: The package's scheme

static void serve(WebKitURISchemeRequest *request, gpointer unused) {
    WebKitWebView *view = webkit_uri_scheme_request_get_web_view(request);
    NAPage *page = view ? g_object_get_data(G_OBJECT(view), "na-page") : NULL;
    if (!page || !page->context) {
        GError *error = g_error_new_literal(G_IO_ERROR, G_IO_ERROR_NOT_FOUND, "Not found");
        webkit_uri_scheme_request_finish_error(request, error);
        g_error_free(error);
        return;
    }
    SoupMessageHeaders *headers = webkit_uri_scheme_request_get_http_headers(request);
    const char *range = headers ? soup_message_headers_get_one(headers, "Range") : NULL;
    page->callbacks.scheme(page->context, g_object_ref(request), webkit_uri_scheme_request_get_uri(request),
                           webkit_uri_scheme_request_get_http_method(request), range);
}

typedef struct {
    WebKitURISchemeRequest *request;
    int32_t status;
    SoupMessageHeaders *headers;
    GBytes *body;
} SchemeReply;

static gboolean finish_scheme(gpointer data) {
    SchemeReply *reply = data;
    gsize length = g_bytes_get_size(reply->body);
    GInputStream *stream = g_memory_input_stream_new_from_bytes(reply->body);
    WebKitURISchemeResponse *response = webkit_uri_scheme_response_new(stream, (gint64)length);
    webkit_uri_scheme_response_set_status(response, (guint)reply->status, NULL);
    const char *type = soup_message_headers_get_content_type(reply->headers, NULL);
    if (type) webkit_uri_scheme_response_set_content_type(response, type);
    webkit_uri_scheme_response_set_http_headers(response, reply->headers);
    webkit_uri_scheme_request_finish_with_response(reply->request, response);
    g_object_unref(response);
    g_object_unref(stream);
    g_bytes_unref(reply->body);
    g_object_unref(reply->request);
    g_free(reply);
    return G_SOURCE_REMOVE;
}

void na_scheme_reply(void *request, int32_t status, const char *const *names, const char *const *values, size_t count,
                     const uint8_t *body, size_t length) {
    SchemeReply *reply = g_new0(SchemeReply, 1);
    reply->request = request;
    reply->status = status;
    // Taken over by the response.
    reply->headers = soup_message_headers_new(SOUP_MESSAGE_HEADERS_RESPONSE);
    for (size_t index = 0; index < count; index++) soup_message_headers_append(reply->headers, names[index], values[index]);
    reply->body = g_bytes_new(body, length);
    on_thread(finish_scheme, reply);
}

// MARK: WebKit's thread

static GMutex started_lock;
static GCond started_signal;
static gboolean thread_started;

// WebKit's thread holds the default context from the start. Every thread takes the default context for its own when it
// has none, so g_main_context_invoke from another thread would otherwise run the work there, on the wrong thread.
static gpointer run(gpointer loop) {
    g_main_context_acquire(main_context);
    g_mutex_lock(&started_lock);
    thread_started = TRUE;
    g_cond_signal(&started_signal);
    g_mutex_unlock(&started_lock);
    g_main_loop_run(loop);
    return NULL;
}

typedef struct {
    const char *scheme;
} Start;

static gboolean start_context(gpointer data) {
    Start *start = data;
    web_context = webkit_web_context_new();
    WebKitWebContext *context = web_context;
    webkit_web_context_register_uri_scheme(context, start->scheme, serve, NULL, NULL);
    WebKitSecurityManager *security = webkit_web_context_get_security_manager(context);
    webkit_security_manager_register_uri_scheme_as_secure(security, start->scheme);
    webkit_security_manager_register_uri_scheme_as_cors_enabled(security, start->scheme);
    return G_SOURCE_REMOVE;
}

void na_start(const char *scheme) {
    static gsize started = 0;
    if (g_once_init_enter(&started)) {
        main_context = g_main_context_default();
        GMainLoop *loop = g_main_loop_new(main_context, FALSE);
        g_thread_new("WebKit", run, loop);
        g_mutex_lock(&started_lock);
        while (!thread_started) g_cond_wait(&started_signal, &started_lock);
        g_mutex_unlock(&started_lock);
        Start start = {.scheme = scheme};
        on_thread_sync(start_context, &start);
        g_once_init_leave(&started, 1);
    }
}

// MARK: Pages

static gboolean on_message(WebKitUserContentManager *manager, JSCValue *value, WebKitScriptMessageReply *reply, NAPage *page) {
    if (!page->context) return FALSE;
    char *json = jsc_value_to_json(value, 0);
    // The value's context goes with the reply, to build the answer in.
    JSCContext *context = jsc_value_get_context(value);
    WebKitScriptMessageReply *held = webkit_script_message_reply_ref(reply);
    void **pair = g_new(void *, 2);
    pair[0] = held;
    pair[1] = g_object_ref(context);
    page->callbacks.message(page->context, pair, json ? json : "null", webkit_web_view_get_uri(page->view));
    g_free(json);
    return TRUE;
}

typedef struct {
    void **pair;
    char *json;
    char *error;
} Answer;

static gboolean answer(gpointer data) {
    Answer *answer = data;
    WebKitScriptMessageReply *reply = answer->pair[0];
    JSCContext *context = answer->pair[1];
    if (answer->error) webkit_script_message_reply_return_error_message(reply, answer->error);
    else {
        JSCValue *value = jsc_value_new_from_json(context, answer->json ? answer->json : "null");
        if (!value) value = jsc_value_new_null(context);
        webkit_script_message_reply_return_value(reply, value);
        g_object_unref(value);
    }
    webkit_script_message_reply_unref(reply);
    g_object_unref(context);
    g_free(answer->pair);
    g_free(answer->json);
    g_free(answer->error);
    g_free(answer);
    return G_SOURCE_REMOVE;
}

void na_reply(void *reply, const char *json, const char *error) {
    Answer *data = g_new0(Answer, 1);
    data->pair = reply;
    data->json = g_strdup(json);
    data->error = g_strdup(error);
    on_thread(answer, data);
}

static gboolean on_decide(WebKitWebView *view, WebKitPolicyDecision *decision, WebKitPolicyDecisionType type, NAPage *page) {
    if (!page->context) {
        webkit_policy_decision_ignore(decision);
        return TRUE;
    }
    gboolean allow = FALSE;
    if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) {
        WebKitNavigationAction *action =
            webkit_navigation_policy_decision_get_navigation_action(WEBKIT_NAVIGATION_POLICY_DECISION(decision));
        const char *uri = webkit_uri_request_get_uri(webkit_navigation_action_get_request(action));
        gboolean link = webkit_navigation_action_get_navigation_type(action) == WEBKIT_NAVIGATION_TYPE_LINK_CLICKED;
        const char *current = webkit_web_view_get_uri(view);
        allow = page->callbacks.navigate(page->context, uri ? uri : "", link, current ? current : "");
    } else if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) {
        WebKitResponsePolicyDecision *response = WEBKIT_RESPONSE_POLICY_DECISION(decision);
        WebKitURIResponse *answer = webkit_response_policy_decision_get_response(response);
        SoupMessageHeaders *headers = webkit_uri_response_get_http_headers(answer);
        const char *disposition = headers ? soup_message_headers_get_one(headers, "Content-Disposition") : NULL;
        const char *uri = webkit_uri_response_get_uri(answer);
        allow = page->callbacks.respond(page->context, uri ? uri : "", webkit_response_policy_decision_is_mime_type_supported(response),
                                        disposition ? disposition : "");
    }
    // A new window is never opened: a server has nobody to show it to.
    if (allow) webkit_policy_decision_use(decision);
    else webkit_policy_decision_ignore(decision);
    return TRUE;
}

static void on_load_changed(WebKitWebView *view, WebKitLoadEvent event, NAPage *page) {
    if (!page->context) return;
    if (event == WEBKIT_LOAD_COMMITTED) {
        const char *uri = webkit_web_view_get_uri(view);
        page->callbacks.committed(page->context, uri ? uri : "");
    } else if (event == WEBKIT_LOAD_FINISHED) page->callbacks.loaded(page->context, NULL);
}

static gboolean on_load_failed(WebKitWebView *view, WebKitLoadEvent event, const char *uri, GError *error, NAPage *page) {
    if (page->context) page->callbacks.loaded(page->context, error ? error->message : "The page did not load.");
    return TRUE;
}

static void on_terminated(WebKitWebView *view, WebKitWebProcessTerminationReason reason, NAPage *page) {
    if (!page->context) return;
    page->callbacks.ended(page->context, reason == WEBKIT_WEB_PROCESS_CRASHED ? "Its web process crashed."
                                         : reason == WEBKIT_WEB_PROCESS_EXCEEDED_MEMORY_LIMIT ? "It used more memory than it may."
                                                                                              : "Its web process ended.");
}

// Servers grant noodlets nothing they would have to ask a person for.
static gboolean on_permission(WebKitWebView *view, WebKitPermissionRequest *request, NAPage *page) {
    webkit_permission_request_deny(request);
    return TRUE;
}

// Nobody can answer an alert, confirm or prompt: each is dismissed at once, rather than holding up the page.
static gboolean on_dialog(WebKitWebView *view, WebKitScriptDialog *dialog, NAPage *page) { return TRUE; }

typedef struct {
    const NAPageSetup *setup;
    NAPage *page;
} Create;

static gboolean create(gpointer data) {
    Create *create = data;
    const NAPageSetup *setup = create->setup;
    NAPage *page = create->page;
    WebKitUserContentManager *manager = webkit_user_content_manager_new();
    for (size_t index = 0; index < setup->frame_script_count; index++) {
        WebKitUserScript *script = webkit_user_script_new(setup->frame_scripts[index], WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
                                                          WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, NULL, NULL);
        webkit_user_content_manager_add_script(manager, script);
        webkit_user_script_unref(script);
    }
    for (size_t index = 0; index < setup->script_count; index++) {
        WebKitUserScript *script = webkit_user_script_new(setup->scripts[index], WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
                                                          WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, NULL, NULL);
        webkit_user_content_manager_add_script(manager, script);
        webkit_user_script_unref(script);
    }
    webkit_user_content_manager_register_script_message_handler_with_reply(manager, "noodle", NULL);
    g_signal_connect(manager, "script-message-with-reply-received::noodle", G_CALLBACK(on_message), page);

    WebKitSettings *settings = webkit_settings_new();
    webkit_settings_set_enable_webgl(settings, TRUE);
    webkit_settings_set_enable_webaudio(settings, TRUE);
    webkit_settings_set_enable_media(settings, TRUE);
    webkit_settings_set_enable_mediasource(settings, TRUE);
    webkit_settings_set_media_playback_requires_user_gesture(settings, FALSE);
    webkit_settings_set_enable_developer_extras(settings, FALSE);
    webkit_settings_set_enable_write_console_messages_to_stdout(settings, FALSE);

    WebKitNetworkSession *session = webkit_network_session_new(setup->data_directory, setup->cache_directory);
    WebKitWebsitePolicies *policies = webkit_website_policies_new_with_policies("autoplay", WEBKIT_AUTOPLAY_ALLOW, NULL);
    WPEDisplay *display = wpe_display_headless_new();
    page->view = g_object_new(WEBKIT_TYPE_WEB_VIEW, "display", display, "user-content-manager", manager, "settings", settings,
                              "network-session", session, "website-policies", policies,
                              "web-context", web_context, NULL);
    g_object_unref(display);
    g_object_unref(policies);
    g_object_unref(session);
    g_object_unref(settings);
    g_object_unref(manager);
    g_object_set_data(G_OBJECT(page->view), "na-page", page);
    wpe_toplevel_resize(wpe_view_get_toplevel(webkit_web_view_get_wpe_view(page->view)), setup->width, setup->height);
    webkit_web_view_set_is_muted(page->view, setup->muted);
    g_signal_connect(page->view, "decide-policy", G_CALLBACK(on_decide), page);
    g_signal_connect(page->view, "load-changed", G_CALLBACK(on_load_changed), page);
    g_signal_connect(page->view, "load-failed", G_CALLBACK(on_load_failed), page);
    g_signal_connect(page->view, "web-process-terminated", G_CALLBACK(on_terminated), page);
    g_signal_connect(page->view, "permission-request", G_CALLBACK(on_permission), page);
    g_signal_connect(page->view, "script-dialog", G_CALLBACK(on_dialog), page);
    return G_SOURCE_REMOVE;
}

NAPage *na_page_new(const NAPageSetup *setup, const NACallbacks *callbacks, void *context, char **error) {
    NAPage *page = g_new0(NAPage, 1);
    page->callbacks = *callbacks;
    page->context = context;
    page->rules = g_strdup(setup->content_rules);
    page->filter_store = g_strdup(setup->filter_store);
    Create data = {.setup = setup, .page = page};
    on_thread_sync(create, &data);
    if (!page->view) {
        *error = g_strdup("WebKit could not make the page.");
        g_free(page->rules);
        g_free(page->filter_store);
        g_free(page);
        return NULL;
    }
    return page;
}

typedef struct {
    NAPage *page;
    char *uri;
} Load;

static void filtered(GObject *store, GAsyncResult *result, gpointer data) {
    Load *load = data;
    GError *error = NULL;
    WebKitUserContentFilter *filter = webkit_user_content_filter_store_save_finish(WEBKIT_USER_CONTENT_FILTER_STORE(store), result, &error);
    g_object_unref(store);
    if (load->page->context && load->page->view) {
        if (filter) {
            webkit_user_content_manager_add_filter(webkit_web_view_get_user_content_manager(load->page->view), filter);
            webkit_web_view_load_uri(load->page->view, load->uri);
        } else load->page->callbacks.loaded(load->page->context, error ? error->message : "Its content rules did not compile.");
    }
    if (filter) webkit_user_content_filter_unref(filter);
    if (error) g_error_free(error);
    g_free(load->uri);
    g_free(load);
}

static gboolean load(gpointer data) {
    Load *load = data;
    if (!load->page->view) {
        g_free(load->uri);
        g_free(load);
    } else if (load->page->rules && load->page->filter_store) {
        // The rules apply before anything of the page loads.
        WebKitUserContentFilterStore *store = webkit_user_content_filter_store_new(load->page->filter_store);
        GBytes *source = g_bytes_new(load->page->rules, strlen(load->page->rules));
        webkit_user_content_filter_store_save(store, "noodlet-rules", source, NULL, filtered, load);
        g_bytes_unref(source);
    } else {
        webkit_web_view_load_uri(load->page->view, load->uri);
        g_free(load->uri);
        g_free(load);
    }
    return G_SOURCE_REMOVE;
}

void na_page_load(NAPage *page, const char *uri) {
    Load *data = g_new0(Load, 1);
    data->page = page;
    data->uri = g_strdup(uri);
    on_thread(load, data);
}

typedef struct {
    NAPage *page;
    char *body;
    void *call;
    NAResult result;
    NAPicture picture;
} Call;

static void evaluated(GObject *view, GAsyncResult *result, gpointer data) {
    Call *call = data;
    GError *error = NULL;
    JSCValue *value = webkit_web_view_call_async_javascript_function_finish(WEBKIT_WEB_VIEW(view), result, &error);
    if (value) {
        char *json = jsc_value_is_undefined(value) ? NULL : jsc_value_to_json(value, 0);
        call->result(call->call, json ? json : "null", NULL);
        g_free(json);
        g_object_unref(value);
    } else call->result(call->call, NULL, error ? error->message : "The script failed.");
    if (error) g_error_free(error);
    g_free(call->body);
    g_free(call);
}

static gboolean evaluate(gpointer data) {
    Call *call = data;
    if (!call->page->view) {
        call->result(call->call, NULL, "The page is closed.");
        g_free(call->body);
        g_free(call);
        return G_SOURCE_REMOVE;
    }
    webkit_web_view_call_async_javascript_function(call->page->view, call->body, -1, NULL, NULL, NULL, NULL, evaluated, call);
    return G_SOURCE_REMOVE;
}

void na_page_evaluate(NAPage *page, const char *body, void *call, NAResult done) {
    Call *data = g_new0(Call, 1);
    data->page = page;
    data->body = g_strdup(body);
    data->call = call;
    data->result = done;
    on_thread(evaluate, data);
}

static void pictured(GObject *view, GAsyncResult *result, gpointer data) {
    Call *call = data;
    GError *error = NULL;
    WebKitImage *image = webkit_web_view_get_snapshot_finish(WEBKIT_WEB_VIEW(view), result, &error);
    if (image) {
        GBytes *bytes = webkit_image_as_bytes(image);
        gsize length = 0;
        const uint8_t *pixels = g_bytes_get_data(bytes, &length);
        call->picture(call->call, (int32_t)webkit_image_get_width(image), (int32_t)webkit_image_get_height(image),
                      (int32_t)webkit_image_get_stride(image), pixels, length, NULL);
        g_object_unref(image);
    } else call->picture(call->call, 0, 0, 0, NULL, 0, error ? error->message : "The page could not be pictured.");
    if (error) g_error_free(error);
    g_free(call);
}

static gboolean picture(gpointer data) {
    Call *call = data;
    if (!call->page->view) {
        call->picture(call->call, 0, 0, 0, NULL, 0, "The page is closed.");
        g_free(call);
        return G_SOURCE_REMOVE;
    }
    webkit_web_view_get_snapshot(call->page->view, WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE, NULL, pictured, call);
    return G_SOURCE_REMOVE;
}

void na_page_picture(NAPage *page, void *call, NAPicture done) {
    Call *data = g_new0(Call, 1);
    data->page = page;
    data->call = call;
    data->picture = done;
    on_thread(picture, data);
}

typedef struct {
    NAPage *page;
    bool muted;
} Mute;

static gboolean mute(gpointer data) {
    Mute *mute = data;
    if (mute->page->view) webkit_web_view_set_is_muted(mute->page->view, mute->muted);
    g_free(mute);
    return G_SOURCE_REMOVE;
}

void na_page_set_muted(NAPage *page, bool muted) {
    Mute *data = g_new0(Mute, 1);
    data->page = page;
    data->muted = muted;
    on_thread(mute, data);
}

typedef struct {
    NAPage *page;
    int32_t kind;
    uint32_t button;
    double x, y, dx, dy;
    uint32_t count;
} Input;

static gboolean point(gpointer data) {
    Input *input = data;
    if (input->page->view) {
        WPEView *view = webkit_web_view_get_wpe_view(input->page->view);
        guint32 time = (guint32)(g_get_monotonic_time() / 1000);
        WPEModifiers held = input->button == 3 ? WPE_MODIFIER_POINTER_BUTTON3 : WPE_MODIFIER_POINTER_BUTTON1;
        WPEEvent *event;
        if (input->kind == 0)
            event = wpe_event_pointer_move_new(WPE_EVENT_POINTER_MOVE, view, WPE_INPUT_SOURCE_MOUSE, time, input->button ? held : 0,
                                               input->x, input->y, 0, 0);
        else
            event = wpe_event_pointer_button_new(input->kind == 1 ? WPE_EVENT_POINTER_DOWN : WPE_EVENT_POINTER_UP, view,
                                                 WPE_INPUT_SOURCE_MOUSE, time, input->kind == 1 ? held : 0, input->button,
                                                 input->x, input->y, input->kind == 1 ? input->count : 0);
        if (event) {
            wpe_view_event(view, event);
            wpe_event_unref(event);
        }
    }
    g_free(input);
    return G_SOURCE_REMOVE;
}

void na_page_pointer(NAPage *page, int32_t kind, uint32_t button, double x, double y, uint32_t count) {
    Input *data = g_new0(Input, 1);
    *data = (Input){.page = page, .kind = kind, .button = button, .x = x, .y = y, .count = count};
    on_thread(point, data);
}

static gboolean scroll(gpointer data) {
    Input *input = data;
    if (input->page->view) {
        WPEView *view = webkit_web_view_get_wpe_view(input->page->view);
        // WebKit takes a mouse's precise deltas 2.5 times over; these are pixels already.
        WPEEvent *event = wpe_event_scroll_new(view, WPE_INPUT_SOURCE_MOUSE, (guint32)(g_get_monotonic_time() / 1000), 0,
                                               input->dx / 2.5, input->dy / 2.5, TRUE, FALSE, input->x, input->y);
        wpe_view_event(view, event);
        wpe_event_unref(event);
    }
    g_free(input);
    return G_SOURCE_REMOVE;
}

void na_page_scroll(NAPage *page, double x, double y, double dx, double dy) {
    Input *data = g_new0(Input, 1);
    *data = (Input){.page = page, .x = x, .y = y, .dx = dx, .dy = dy};
    on_thread(scroll, data);
}

static gboolean stop(gpointer data) {
    NAPage *page = data;
    page->context = NULL;
    if (page->view) {
        g_object_set_data(G_OBJECT(page->view), "na-page", NULL);
        g_signal_handlers_disconnect_by_data(page->view, page);
        g_signal_handlers_disconnect_by_data(webkit_web_view_get_user_content_manager(page->view), page);
        webkit_web_view_terminate_web_process(page->view);
        g_object_unref(page->view);
        page->view = NULL;
    }
    return G_SOURCE_REMOVE;
}

// The page's few bytes stay: calls still queued for WebKit's thread find it closed.
void na_page_stop(NAPage *page) { on_thread_sync(stop, page); }

void na_free(void *pointer) { g_free(pointer); }
