// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "CNoodleWPE.h"
#include "Proxy.h"

#include <libsoup/soup.h>
#include <png.h>
#include <string.h>
#include <wpe/headless/wpe-headless.h>
#include <wpe/webkit.h>

struct NWPage {
    WebKitWebView *view;
    NWCallbacks callbacks;
    void *context;
    // Its content rules, until they are compiled and in place; meanwhile nothing loads.
    char *rules;
    char *filter_store;
    // The address asked for while the rules compile, loaded once they are in place.
    char *pending;
    // Terminating one related view's process would also kill its opener or its other windows.
    bool related;
};

struct NWSession {
    WebKitNetworkSession *session;
    NWSessionCallbacks callbacks;
    void *context;
    char *downloads;
    // The most one download may bring, in bytes; 0 for any.
    guint64 largest;
};

// WebKit's thread runs GLib's default main loop, and WebKit takes it for its main thread, as the first to call it.
static GMainContext *main_context;
// Kept for the life of the process. WebKit's default one is disposed by an exit handler, on whichever thread exits,
// which WebKit refuses as not its own.
static WebKitWebContext *web_context;
// The downloads under way, which a cancel may still reach; only WebKit's thread uses it.
static GHashTable *downloads;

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

// MARK: The pages' own scheme

static void serve(WebKitURISchemeRequest *request, gpointer unused) {
    WebKitWebView *view = webkit_uri_scheme_request_get_web_view(request);
    NWPage *page = view ? g_object_get_data(G_OBJECT(view), "nw-page") : NULL;
    if (!page || !page->context || !page->callbacks.scheme) {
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

void nw_scheme_reply(void *request, int32_t status, const char *const *names, const char *const *values, size_t count,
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
    const char *token;
    NWPublicAddress check;
} Start;

static char *proxy_endpoint;

const char *nw_proxy_error(void) {
    return proxy_endpoint ? NULL : "The page could not open because the server's web proxy could not start. Ask the server administrator to check local socket access and restart the service.";
}

static gboolean start_context(gpointer data) {
    Start *start = data;
    web_context = webkit_web_context_new();
    proxy_endpoint = nw_proxy_start(start->token, start->check);
    downloads = g_hash_table_new(g_direct_hash, g_direct_equal);
    if (start->scheme) {
        webkit_web_context_register_uri_scheme(web_context, start->scheme, serve, NULL, NULL);
        WebKitSecurityManager *security = webkit_web_context_get_security_manager(web_context);
        webkit_security_manager_register_uri_scheme_as_secure(security, start->scheme);
        webkit_security_manager_register_uri_scheme_as_cors_enabled(security, start->scheme);
    }
    return G_SOURCE_REMOVE;
}

void nw_start(const char *scheme, const char *token, NWPublicAddress check) {
    static gsize started = 0;
    if (g_once_init_enter(&started)) {
        main_context = g_main_context_default();
        GMainLoop *loop = g_main_loop_new(main_context, FALSE);
        g_thread_new("WebKit", run, loop);
        g_mutex_lock(&started_lock);
        while (!thread_started) g_cond_wait(&started_signal, &started_lock);
        g_mutex_unlock(&started_lock);
        Start start = {.scheme = scheme, .token = token, .check = check};
        on_thread_sync(start_context, &start);
        g_once_init_leave(&started, 1);
    }
}

// MARK: Sessions and their downloads

static void download_failed(WebKitDownload *download, GError *error, NWSession *session) {
    // Kept until it finishes, which comes next; why it was stopped here, if it was, says more than WebKit's cancel.
    if (g_object_get_data(G_OBJECT(download), "nw-error")) return;
    g_object_set_data_full(G_OBJECT(download), "nw-error", g_strdup(error ? error->message : "The download failed."), g_free);
}

static void download_received(WebKitDownload *download, guint64 length, NWSession *session) {
    if (!session->largest || webkit_download_get_received_data_length(download) <= session->largest) return;
    if (g_object_get_data(G_OBJECT(download), "nw-error")) return;
    g_object_set_data_full(G_OBJECT(download), "nw-error",
                           g_strdup_printf("It is larger than %" G_GUINT64_FORMAT " MB, the most a browser here downloads.",
                                           session->largest / 1048576), g_free);
    webkit_download_cancel(download);
}

static void download_finished(WebKitDownload *download, NWSession *session) {
    g_hash_table_remove(downloads, download);
    const char *error = g_object_get_data(G_OBJECT(download), "nw-error");
    if (session->callbacks.download_finished) session->callbacks.download_finished(session->context, download, error);
    g_signal_handlers_disconnect_by_data(download, session);
    g_object_unref(download);
}

// Every download lands in the session's folder under a name of its own; the host moves it where it belongs.
static gboolean decide_destination(WebKitDownload *download, const char *suggested, NWSession *session) {
    char *name = g_uuid_string_random();
    char *path = g_build_filename(session->downloads, name, NULL);
    g_mkdir_with_parents(session->downloads, 0700);
    webkit_download_set_destination(download, path);
    WebKitWebView *view = webkit_download_get_web_view(download);
    NWPage *page = view ? g_object_get_data(G_OBJECT(view), "nw-page") : NULL;
    WebKitURIRequest *request = webkit_download_get_request(download);
    const char *uri = request ? webkit_uri_request_get_uri(request) : NULL;
    if (session->callbacks.download)
        session->callbacks.download(session->context, download, page ? page->context : NULL, uri ? uri : "",
                                    suggested ? suggested : "download", path);
    g_free(path);
    g_free(name);
    return TRUE;
}

static void download_started(WebKitNetworkSession *network, WebKitDownload *download, NWSession *session) {
    g_object_ref(download);
    g_hash_table_add(downloads, download);
    g_signal_connect(download, "decide-destination", G_CALLBACK(decide_destination), session);
    g_signal_connect(download, "failed", G_CALLBACK(download_failed), session);
    g_signal_connect(download, "received-data", G_CALLBACK(download_received), session);
    g_signal_connect(download, "finished", G_CALLBACK(download_finished), session);
}

typedef struct {
    NWSession *session;
    const char *data;
    const char *cache;
    bool local_network;
} MakeSession;

// Both a browser profile and a noodlet's private session install their policy before
// WebKit sees the first page. A missing listener must never mean a direct connection.
static WebKitNetworkSession *network_session(const char *data, const char *cache, bool local_network) {
    if (!local_network && !proxy_endpoint) return NULL;
    WebKitNetworkSession *session = webkit_network_session_new(data, cache);
    if (!local_network) {
        // The username tags a session for the connection limit. The password is private to this service.
        g_autofree char *identifier = g_uuid_string_random();
        g_autofree char *uri = g_strdup_printf("socks5://%s:%s", identifier, proxy_endpoint);
        WebKitNetworkProxySettings *proxy = webkit_network_proxy_settings_new(uri, NULL);
        if (!proxy) {
            g_object_unref(session);
            return NULL;
        }
        webkit_network_session_set_proxy_settings(session, WEBKIT_NETWORK_PROXY_MODE_CUSTOM, proxy);
        webkit_network_proxy_settings_free(proxy);
    }
    return session;
}

static gboolean make_session(gpointer data) {
    MakeSession *make = data;
    make->session->session = network_session(make->data, make->cache, make->local_network);
    if (!make->session->session) return G_SOURCE_REMOVE;
    g_signal_connect(make->session->session, "download-started", G_CALLBACK(download_started), make->session);
    return G_SOURCE_REMOVE;
}

NWSession *nw_session_new(const char *data_directory, const char *cache_directory, const char *download_directory,
                          uint64_t largest_download, bool local_network, const NWSessionCallbacks *callbacks, void *context) {
    NWSession *session = g_new0(NWSession, 1);
    session->callbacks = *callbacks;
    session->context = context;
    session->downloads = g_strdup(download_directory);
    session->largest = largest_download;
    MakeSession make = {.session = session, .data = data_directory, .cache = cache_directory, .local_network = local_network};
    on_thread_sync(make_session, &make);
    if (!session->session) {
        g_free(session->downloads);
        g_free(session);
        return NULL;
    }
    return session;
}

typedef struct {
    NWSession *session;
    void *call;
    NWDone done;
} Clear;

static void cleared(GObject *manager, GAsyncResult *result, gpointer data) {
    Clear *clear = data;
    GError *error = NULL;
    webkit_website_data_manager_clear_finish(WEBKIT_WEBSITE_DATA_MANAGER(manager), result, &error);
    clear->done(clear->call, error ? error->message : NULL);
    if (error) g_error_free(error);
    g_free(clear);
}

static gboolean clear_session(gpointer data) {
    Clear *clear = data;
    WebKitWebsiteDataManager *manager = webkit_network_session_get_website_data_manager(clear->session->session);
    webkit_website_data_manager_clear(manager, WEBKIT_WEBSITE_DATA_ALL, 0, NULL, cleared, clear);
    return G_SOURCE_REMOVE;
}

void nw_session_clear(NWSession *session, void *call, NWDone done) {
    Clear *clear = g_new0(Clear, 1);
    *clear = (Clear){.session = session, .call = call, .done = done};
    on_thread(clear_session, clear);
}

static gboolean free_session(gpointer data) {
    NWSession *session = data;
    // A download still under way says nothing more.
    GHashTableIter iterator;
    gpointer download;
    g_hash_table_iter_init(&iterator, downloads);
    while (g_hash_table_iter_next(&iterator, &download, NULL)) g_signal_handlers_disconnect_by_data(download, session);
    g_signal_handlers_disconnect_by_data(session->session, session);
    g_object_unref(session->session);
    g_free(session->downloads);
    g_free(session);
    return G_SOURCE_REMOVE;
}

void nw_session_free(NWSession *session) { on_thread_sync(free_session, session); }

static gboolean cancel_download(gpointer download) {
    if (g_hash_table_contains(downloads, download)) webkit_download_cancel(download);
    return G_SOURCE_REMOVE;
}

void nw_download_cancel(void *download) { on_thread(cancel_download, download); }

// MARK: Pages

static gboolean on_message(WebKitUserContentManager *manager, JSCValue *value, WebKitScriptMessageReply *reply, NWPage *page) {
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

void nw_reply(void *reply, const char *json, const char *error) {
    Answer *data = g_new0(Answer, 1);
    data->pair = reply;
    data->json = g_strdup(json);
    data->error = g_strdup(error);
    on_thread(answer, data);
}

static gboolean on_decide(WebKitWebView *view, WebKitPolicyDecision *decision, WebKitPolicyDecisionType type, NWPage *page) {
    if (!page->context) {
        webkit_policy_decision_ignore(decision);
        return TRUE;
    }
    int32_t outcome = 0;
    if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) {
        WebKitNavigationAction *action =
            webkit_navigation_policy_decision_get_navigation_action(WEBKIT_NAVIGATION_POLICY_DECISION(decision));
        const char *uri = webkit_uri_request_get_uri(webkit_navigation_action_get_request(action));
        gboolean link = webkit_navigation_action_get_navigation_type(action) == WEBKIT_NAVIGATION_TYPE_LINK_CLICKED;
        const char *current = webkit_web_view_get_uri(view);
        // Nothing goes anywhere before the page's rules are in place, whoever asks.
        outcome = page->callbacks.navigate(page->context, uri ? uri : "", link, current ? current : "") && !page->rules ? 1 : 0;
    } else if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) {
        WebKitResponsePolicyDecision *response = WEBKIT_RESPONSE_POLICY_DECISION(decision);
        WebKitURIResponse *answer = webkit_response_policy_decision_get_response(response);
        SoupMessageHeaders *headers = webkit_uri_response_get_http_headers(answer);
        const char *disposition = headers ? soup_message_headers_get_one(headers, "Content-Disposition") : NULL;
        GString *lines = g_string_new(NULL);
        if (headers) {
            SoupMessageHeadersIter iterator;
            const char *name, *value;
            soup_message_headers_iter_init(&iterator, headers);
            while (soup_message_headers_iter_next(&iterator, &name, &value)) g_string_append_printf(lines, "%s: %s\n", name, value);
        }
        const char *uri = webkit_uri_response_get_uri(answer);
        outcome = page->callbacks.respond(page->context, uri ? uri : "", webkit_response_policy_decision_is_mime_type_supported(response),
                                          disposition ? disposition : "", webkit_response_policy_decision_is_main_frame_main_resource(response),
                                          (int32_t)webkit_uri_response_get_status_code(answer), lines->str);
        g_string_free(lines, TRUE);
    } else if (type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
        // Let WebKit ask for a related view through create, preserving the link's own opener policy.
        outcome = page->callbacks.popup && !page->rules ? 1 : 0;
    }
    if (outcome == 2) webkit_policy_decision_download(decision);
    else if (outcome == 1) webkit_policy_decision_use(decision);
    else webkit_policy_decision_ignore(decision);
    return TRUE;
}

static void on_load_changed(WebKitWebView *view, WebKitLoadEvent event, NWPage *page) {
    if (!page->context) return;
    if (event == WEBKIT_LOAD_STARTED) {
        if (page->callbacks.started) page->callbacks.started(page->context);
    } else if (event == WEBKIT_LOAD_COMMITTED) {
        const char *uri = webkit_web_view_get_uri(view);
        page->callbacks.committed(page->context, uri ? uri : "");
    } else if (event == WEBKIT_LOAD_FINISHED) page->callbacks.loaded(page->context, NULL, false);
}

static gboolean on_load_failed(WebKitWebView *view, WebKitLoadEvent event, const char *uri, GError *error, NWPage *page) {
    if (!page->context) return TRUE;
    // A load that gave way to another, or became a download, ends as if it failed.
    bool interrupted = error && (g_error_matches(error, WEBKIT_NETWORK_ERROR, WEBKIT_NETWORK_ERROR_CANCELLED) ||
                                 g_error_matches(error, WEBKIT_POLICY_ERROR, WEBKIT_POLICY_ERROR_FRAME_LOAD_INTERRUPTED_BY_POLICY_CHANGE));
    page->callbacks.loaded(page->context, error ? error->message : "The page did not load.", interrupted);
    return TRUE;
}

static void on_terminated(WebKitWebView *view, WebKitWebProcessTerminationReason reason, NWPage *page) {
    if (!page->context) return;
    page->callbacks.ended(page->context, reason == WEBKIT_WEB_PROCESS_CRASHED ? "Its web process crashed."
                                         : reason == WEBKIT_WEB_PROCESS_EXCEEDED_MEMORY_LIMIT ? "It used more memory than it may."
                                                                                              : "Its web process ended.");
}

static void on_changed(WebKitWebView *view, GParamSpec *property, NWPage *page) {
    if (!page->context || !page->callbacks.changed) return;
    const char *uri = webkit_web_view_get_uri(view), *title = webkit_web_view_get_title(view);
    page->callbacks.changed(page->context, uri ? uri : "", title ? title : "", webkit_web_view_is_loading(view));
}

// A server grants pages nothing they would have to ask a person for.
static gboolean on_permission(WebKitWebView *view, WebKitPermissionRequest *request, NWPage *page) {
    webkit_permission_request_deny(request);
    return TRUE;
}

// Without a dialog callback nobody can answer an alert, confirm or prompt: each is dismissed at once, rather than
// holding up the page.
static gboolean on_dialog(WebKitWebView *view, WebKitScriptDialog *dialog, NWPage *page) {
    if (!page->context || !page->callbacks.dialog) return TRUE;
    int32_t kind = 0;
    switch (webkit_script_dialog_get_dialog_type(dialog)) {
    case WEBKIT_SCRIPT_DIALOG_ALERT: kind = 0; break;
    case WEBKIT_SCRIPT_DIALOG_CONFIRM: kind = 1; break;
    case WEBKIT_SCRIPT_DIALOG_PROMPT: kind = 2; break;
    case WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM: kind = 3; break;
    }
    const char *text = kind == 2 ? webkit_script_dialog_prompt_get_default_text(dialog) : NULL;
    page->callbacks.dialog(page->context, webkit_script_dialog_ref(dialog), kind, webkit_script_dialog_get_message(dialog), text);
    return TRUE;
}

typedef struct {
    WebKitScriptDialog *dialog;
    bool accept;
    char *text;
} DialogAnswer;

static gboolean answer_dialog(gpointer data) {
    DialogAnswer *answer = data;
    WebKitScriptDialogType type = webkit_script_dialog_get_dialog_type(answer->dialog);
    if (type == WEBKIT_SCRIPT_DIALOG_CONFIRM || type == WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM)
        webkit_script_dialog_confirm_set_confirmed(answer->dialog, answer->accept);
    // A prompt answered no gives the page null, as it does without an answer.
    else if (type == WEBKIT_SCRIPT_DIALOG_PROMPT && answer->accept) webkit_script_dialog_prompt_set_text(answer->dialog, answer->text ? answer->text : "");
    webkit_script_dialog_close(answer->dialog);
    webkit_script_dialog_unref(answer->dialog);
    g_free(answer->text);
    g_free(answer);
    return G_SOURCE_REMOVE;
}

void nw_dialog_answer(void *dialog, bool accept, const char *text) {
    DialogAnswer *answer = g_new0(DialogAnswer, 1);
    *answer = (DialogAnswer){.dialog = dialog, .accept = accept, .text = g_strdup(text)};
    on_thread(answer_dialog, answer);
}

static gboolean on_choose(WebKitWebView *view, WebKitFileChooserRequest *request, NWPage *page) {
    if (!page->context || !page->callbacks.choose) {
        webkit_file_chooser_request_cancel(request);
        return TRUE;
    }
    page->callbacks.choose(page->context, g_object_ref(request), webkit_file_chooser_request_get_select_multiple(request));
    return TRUE;
}

typedef struct {
    WebKitFileChooserRequest *request;
    char **paths;
} Choice;

static gboolean choose_files(gpointer data) {
    Choice *choice = data;
    if (choice->paths && choice->paths[0]) webkit_file_chooser_request_select_files(choice->request, (const char *const *)choice->paths);
    else webkit_file_chooser_request_cancel(choice->request);
    g_object_unref(choice->request);
    g_strfreev(choice->paths);
    g_free(choice);
    return G_SOURCE_REMOVE;
}

void nw_choose_files(void *request, const char *const *paths, size_t count) {
    Choice *choice = g_new0(Choice, 1);
    choice->request = request;
    choice->paths = g_new0(char *, count + 1);
    for (size_t index = 0; index < count; index++) choice->paths[index] = g_strdup(paths[index]);
    on_thread(choose_files, choice);
}

static void connect_view(NWPage *page, int width, int height, bool muted);

static WebKitWebView *on_create(WebKitWebView *view, WebKitNavigationAction *action, NWPage *page) {
    if (!page->context || !page->callbacks.popup || page->rules) return NULL;
    const char *uri = webkit_uri_request_get_uri(webkit_navigation_action_get_request(action));
    if (uri && *uri && !page->callbacks.navigate(page->context, uri, false, webkit_web_view_get_uri(view))) return NULL;

    // The related view inherits the network session. Reuse the browser's scripts and already compiled rules
    // from the start, including for a window the opener writes into before its first navigation.
    NWPage *child = g_new0(NWPage, 1);
    child->callbacks = page->callbacks;
    child->view = g_object_new(WEBKIT_TYPE_WEB_VIEW, "related-view", view,
                               "settings", webkit_web_view_get_settings(view), "website-policies", webkit_web_view_get_website_policies(view),
                               "user-content-manager", webkit_web_view_get_user_content_manager(view), NULL);
    child->context = page->callbacks.popup(page->context, child);
    page->related = child->related = true;
    WPEView *parent = webkit_web_view_get_wpe_view(view);
    connect_view(child, wpe_view_get_width(parent), wpe_view_get_height(parent), webkit_web_view_get_is_muted(view));
    return g_object_ref(child->view);
}

static void on_close(WebKitWebView *view, NWPage *page) {
    if (page->context && page->callbacks.closed) page->callbacks.closed(page->context);
}

// A provisional process can still be setting up its mounts after the view stops. Even an answer
// from the visible page can come from a different process. Count launches in the context itself.
// Only the Browser installs this extension. The lock also serves waiters outside WebKit's thread.
static GMutex launch_lock;
static GCond launch_changed;
static GQueue launching = G_QUEUE_INIT;
static guint64 last_launch;

typedef struct {
    guint64 serial;
    gint64 started;
} Launch;

// A process that exits before loading the extension never replies. Its mounts are made at
// launch, so it may hold up deletion for at most 30 seconds, including the time between retries.
static void expire_launches(GQueue *queue, gint64 now) {
    Launch *launch;
    while ((launch = g_queue_peek_head(queue)) && now - launch->started > 30 * G_TIME_SPAN_SECOND)
        g_free(g_queue_pop_head(queue));
}

static void record_launch(GQueue *queue, guint64 serial, gint64 now) {
    expire_launches(queue, now);
    Launch *launch = g_new(Launch, 1);
    *launch = (Launch){.serial = serial, .started = now};
    g_queue_push_tail(queue, launch);
}

static void acknowledge_launch(GQueue *queue, guint64 serial) {
    for (GList *item = queue->head; item; item = item->next) {
        Launch *launch = item->data;
        if (launch->serial == serial) {
            g_queue_delete_link(queue, item);
            g_free(launch);
            break;
        }
    }
}

static void process_starting(WebKitWebContext *context, gpointer unused) {
    g_mutex_lock(&launch_lock);
    guint64 serial = ++last_launch;
    record_launch(&launching, serial, g_get_monotonic_time());
    g_mutex_unlock(&launch_lock);
    webkit_web_context_set_web_process_extensions_initialization_user_data(context, g_variant_new_uint64(serial));
}

static gboolean process_ready(WebKitWebContext *context, WebKitUserMessage *message, gpointer unused) {
    if (!g_str_equal(webkit_user_message_get_name(message), "noodle-process-ready")) return FALSE;
    GVariant *value = webkit_user_message_get_parameters(message);
    if (!value || !g_variant_is_of_type(value, G_VARIANT_TYPE_UINT64)) return FALSE;
    g_mutex_lock(&launch_lock);
    acknowledge_launch(&launching, g_variant_get_uint64(value));
    g_cond_broadcast(&launch_changed);
    g_mutex_unlock(&launch_lock);
    return TRUE;
}

uint64_t nw_launch_sequence(void) {
    g_mutex_lock(&launch_lock);
    guint64 serial = last_launch;
    g_mutex_unlock(&launch_lock);
    return serial;
}

// Only launches overlapping this session matter. Later starts must not extend an existing wait.
static bool pending_launch(GQueue *queue, guint64 after, guint64 through, gint64 now) {
    expire_launches(queue, now);
    for (GList *item = queue->head; item; item = item->next) {
        Launch *launch = item->data;
        if (launch->serial > after && launch->serial <= through) return true;
    }
    return false;
}

bool nw_wait_for_launches(uint64_t after, uint64_t through) {
    gint64 deadline = g_get_monotonic_time() + 5 * G_TIME_SPAN_SECOND;
    g_mutex_lock(&launch_lock);
    while (pending_launch(&launching, after, through, g_get_monotonic_time())) {
        if (!g_cond_wait_until(&launch_changed, &launch_lock, deadline)) break;
    }
    bool ready = !pending_launch(&launching, after, through, g_get_monotonic_time());
    g_mutex_unlock(&launch_lock);
    return ready;
}

static gboolean frame_extension(gpointer directory) {
    g_signal_connect(web_context, "user-message-received", G_CALLBACK(process_ready), NULL);
    g_signal_connect(web_context, "initialize-web-process-extensions", G_CALLBACK(process_starting), NULL);
    webkit_web_context_set_web_process_extensions_directory(web_context, directory);
    return G_SOURCE_REMOVE;
}

void nw_frame_extension(const char *directory) {
    static gsize installed;
    if (g_once_init_enter(&installed)) {
        on_thread_sync(frame_extension, (gpointer)directory);
        g_once_init_leave(&installed, 1);
    }
}

static gboolean on_frame(WebKitWebView *view, WebKitUserMessage *message, NWPage *page) {
    if (!page->context || !g_str_equal(webkit_user_message_get_name(message), "frame")) return FALSE;
    const char *name, *uri;
    gboolean present;
    g_variant_get(webkit_user_message_get_parameters(message), "(&s&sb)", &name, &uri, &present);
    page->callbacks.frame(page->context, name, present ? uri : NULL);
    return TRUE;
}

static void connect_view(NWPage *page, int width, int height, bool muted) {
    g_object_set_data(G_OBJECT(page->view), "nw-page", page);
    wpe_toplevel_resize(wpe_view_get_toplevel(webkit_web_view_get_wpe_view(page->view)), width, height);
    webkit_web_view_set_is_muted(page->view, muted);
    g_signal_connect(page->view, "decide-policy", G_CALLBACK(on_decide), page);
    g_signal_connect(page->view, "load-changed", G_CALLBACK(on_load_changed), page);
    g_signal_connect(page->view, "load-failed", G_CALLBACK(on_load_failed), page);
    g_signal_connect(page->view, "web-process-terminated", G_CALLBACK(on_terminated), page);
    g_signal_connect(page->view, "permission-request", G_CALLBACK(on_permission), page);
    g_signal_connect(page->view, "script-dialog", G_CALLBACK(on_dialog), page);
    g_signal_connect(page->view, "run-file-chooser", G_CALLBACK(on_choose), page);
    g_signal_connect(page->view, "create", G_CALLBACK(on_create), page);
    g_signal_connect(page->view, "close", G_CALLBACK(on_close), page);
    if (page->callbacks.frame) g_signal_connect(page->view, "user-message-received", G_CALLBACK(on_frame), page);
    if (page->callbacks.changed) {
        g_signal_connect(page->view, "notify::uri", G_CALLBACK(on_changed), page);
        g_signal_connect(page->view, "notify::title", G_CALLBACK(on_changed), page);
        g_signal_connect(page->view, "notify::is-loading", G_CALLBACK(on_changed), page);
    }
}

typedef struct {
    const NWPageSetup *setup;
    NWPage *page;
} Create;

static void filter_page(NWPage *page);

static gboolean create(gpointer data) {
    Create *create = data;
    const NWPageSetup *setup = create->setup;
    NWPage *page = create->page;
    WebKitNetworkSession *session = setup->session ? g_object_ref(setup->session->session)
                                                   : network_session(setup->data_directory, setup->cache_directory, setup->local_network);
    if (!session) return G_SOURCE_REMOVE;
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
    if (page->callbacks.message) {
        webkit_user_content_manager_register_script_message_handler_with_reply(manager, "noodle", NULL);
        g_signal_connect(manager, "script-message-with-reply-received::noodle", G_CALLBACK(on_message), page);
    }

    WebKitSettings *settings = webkit_settings_new();
    // Headless WPE can deliver wheel events without moving the page when threaded scrolling is on.
    // Let WebKit scroll on its main thread, including inside overflow containers.
    g_autoptr(WebKitFeatureList) features = webkit_settings_get_all_features();
    WebKitFeature *threaded = webkit_feature_list_find(features, "ThreadedScrolling");
    if (threaded) webkit_settings_set_feature_enabled(settings, threaded, FALSE);
    // WebRTC has its own transport outside the session proxy.
    webkit_settings_set_enable_webrtc(settings, FALSE);
    webkit_settings_set_enable_webgl(settings, TRUE);
    webkit_settings_set_enable_webaudio(settings, TRUE);
    webkit_settings_set_enable_media(settings, TRUE);
    webkit_settings_set_enable_mediasource(settings, TRUE);
    webkit_settings_set_media_playback_requires_user_gesture(settings, FALSE);
    webkit_settings_set_enable_developer_extras(settings, FALSE);
    webkit_settings_set_enable_write_console_messages_to_stdout(settings, FALSE);
    webkit_settings_set_javascript_can_open_windows_automatically(settings, setup->popups);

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
    connect_view(page, setup->width, setup->height, setup->muted);
    filter_page(page);
    return G_SOURCE_REMOVE;
}

NWPage *nw_page_new(const NWPageSetup *setup, const NWCallbacks *callbacks, void *context, char **error) {
    NWPage *page = g_new0(NWPage, 1);
    page->callbacks = *callbacks;
    page->context = context;
    page->rules = g_strdup(setup->content_rules);
    page->filter_store = g_strdup(setup->filter_store);
    Create data = {.setup = setup, .page = page};
    on_thread_sync(create, &data);
    if (!page->view) {
        const char *reason = setup->local_network ? NULL : nw_proxy_error();
        *error = g_strdup(reason ? reason : "WebKit could not make the page.");
        g_free(page->rules);
        g_free(page->filter_store);
        g_free(page);
        return NULL;
    }
    return page;
}

typedef struct {
    NWPage *page;
    char *uri;
} Load;

static void filtered(GObject *store, GAsyncResult *result, gpointer data) {
    NWPage *page = data;
    GError *error = NULL;
    WebKitUserContentFilter *filter = webkit_user_content_filter_store_save_finish(WEBKIT_USER_CONTENT_FILTER_STORE(store), result, &error);
    g_object_unref(store);
    if (filter && page->view) {
        // Compiled once: the rules stay with the page for every load after this one.
        webkit_user_content_manager_add_filter(webkit_web_view_get_user_content_manager(page->view), filter);
        g_clear_pointer(&page->rules, g_free);
        if (page->pending) webkit_web_view_load_uri(page->view, page->pending);
    } else if (!filter && page->context && page->callbacks.loaded) {
        // Without its rules the page stays where it is.
        page->callbacks.loaded(page->context, error ? error->message : "Its content rules did not compile.", false);
    }
    g_clear_pointer(&page->pending, g_free);
    if (filter) webkit_user_content_filter_unref(filter);
    if (error) g_error_free(error);
}

// The rules apply before anything of the page loads: compiled as it is made, and every load waits for them.
static void filter_page(NWPage *page) {
    if (!page->rules || !page->filter_store) {
        g_clear_pointer(&page->rules, g_free);
        return;
    }
    WebKitUserContentFilterStore *store = webkit_user_content_filter_store_new(page->filter_store);
    GBytes *source = g_bytes_new(page->rules, strlen(page->rules));
    webkit_user_content_filter_store_save(store, "noodle-rules", source, NULL, filtered, page);
    g_bytes_unref(source);
}

static gboolean load(gpointer data) {
    Load *load = data;
    if (load->page->view && load->page->rules) {
        g_free(load->page->pending);
        load->page->pending = load->uri;
        load->uri = NULL;
    } else if (load->page->view) {
        webkit_web_view_load_uri(load->page->view, load->uri);
    }
    g_free(load->uri);
    g_free(load);
    return G_SOURCE_REMOVE;
}

void nw_page_load(NWPage *page, const char *uri) {
    Load *data = g_new0(Load, 1);
    data->page = page;
    data->uri = g_strdup(uri);
    on_thread(load, data);
}

typedef struct {
    NWPage *page;
    int32_t action;
} Go;

static gboolean go(gpointer data) {
    Go *go = data;
    WebKitWebView *view = go->page->view;
    if (view) switch (go->action) {
        case 0: webkit_web_view_go_back(view); break;
        case 1: webkit_web_view_go_forward(view); break;
        case 2: webkit_web_view_reload(view); break;
        case 3: webkit_web_view_stop_loading(view); break;
        }
    g_free(go);
    return G_SOURCE_REMOVE;
}

void nw_page_go(NWPage *page, int32_t action) {
    Go *data = g_new0(Go, 1);
    *data = (Go){.page = page, .action = action};
    on_thread(go, data);
}

typedef struct {
    NWPage *page;
    char *body;
    char *world;
    char *frame;
    void *call;
    NWResult result;
    NWPicture picture;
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
    g_free(call->world);
    g_free(call);
}

static void frame_result(GObject *view, GAsyncResult *result, gpointer data) {
    Call *call = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(WebKitUserMessage) message = webkit_web_view_send_message_to_page_finish(WEBKIT_WEB_VIEW(view), result, &error);
    if (message) {
        const char *text = g_variant_get_string(webkit_user_message_get_parameters(message), NULL);
        gboolean success = g_str_equal(webkit_user_message_get_name(message), "result");
        call->result(call->call, success ? text : NULL, success ? NULL : text);
    } else call->result(call->call, NULL, error ? error->message : "Frame is no longer available.");
    g_free(call);
}

static gboolean evaluate(gpointer data) {
    Call *call = data;
    if (!call->page->view) {
        call->result(call->call, NULL, "The page is closed.");
        g_free(call->frame);
        g_free(call->body);
        g_free(call->world);
        g_free(call);
        return G_SOURCE_REMOVE;
    }
    if (call->frame) {
        GVariant *args = g_variant_new("(ssb)", call->frame, call->body, call->world != NULL);
        g_free(call->frame);
        g_free(call->body);
        g_free(call->world);
        webkit_web_view_send_message_to_page(call->page->view, webkit_user_message_new("evaluate", args), NULL, frame_result, call);
        return G_SOURCE_REMOVE;
    }
    webkit_web_view_call_async_javascript_function(call->page->view, call->body, -1, NULL, call->world, NULL, NULL, evaluated, call);
    return G_SOURCE_REMOVE;
}

void nw_page_evaluate(NWPage *page, const char *body, const char *world, void *call, NWResult done) {
    nw_page_evaluate_frame(page, NULL, body, world, call, done);
}

void nw_page_evaluate_frame(NWPage *page, const char *frame, const char *body, const char *world, void *call, NWResult done) {
    Call *data = g_new0(Call, 1);
    data->page = page;
    data->frame = g_strdup(frame);
    data->body = g_strdup(body);
    data->world = g_strdup(world);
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

void nw_page_picture(NWPage *page, void *call, NWPicture done) {
    Call *data = g_new0(Call, 1);
    data->page = page;
    data->call = call;
    data->picture = done;
    on_thread(picture, data);
}

typedef struct {
    NWPage *page;
    bool muted;
} Mute;

static gboolean mute(gpointer data) {
    Mute *mute = data;
    if (mute->page->view) webkit_web_view_set_is_muted(mute->page->view, mute->muted);
    g_free(mute);
    return G_SOURCE_REMOVE;
}

void nw_page_set_muted(NWPage *page, bool muted) {
    Mute *data = g_new0(Mute, 1);
    data->page = page;
    data->muted = muted;
    on_thread(mute, data);
}

typedef struct {
    NWPage *page;
    int32_t kind;
    uint32_t button;
    double x, y, dx, dy;
    uint32_t count;
    uint32_t keyval;
    bool pressed;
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

void nw_page_pointer(NWPage *page, int32_t kind, uint32_t button, double x, double y, uint32_t count) {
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

void nw_page_scroll(NWPage *page, double x, double y, double dx, double dy) {
    Input *data = g_new0(Input, 1);
    *data = (Input){.page = page, .x = x, .y = y, .dx = dx, .dy = dy};
    on_thread(scroll, data);
}

static gboolean key(gpointer data) {
    Input *input = data;
    if (input->page->view) {
        WPEView *view = webkit_web_view_get_wpe_view(input->page->view);
        // The keyboard is focused on the page, as a person's would be when they type into it.
        wpe_view_focus_in(view);
        WPEEvent *event = wpe_event_keyboard_new(input->pressed ? WPE_EVENT_KEYBOARD_KEY_DOWN : WPE_EVENT_KEYBOARD_KEY_UP, view,
                                                 WPE_INPUT_SOURCE_KEYBOARD, (guint32)(g_get_monotonic_time() / 1000), 0, 0, input->keyval);
        wpe_view_event(view, event);
        wpe_event_unref(event);
    }
    g_free(input);
    return G_SOURCE_REMOVE;
}

void nw_page_key(NWPage *page, uint32_t keyval, bool pressed) {
    Input *data = g_new0(Input, 1);
    *data = (Input){.page = page, .keyval = keyval, .pressed = pressed};
    on_thread(key, data);
}

uint32_t nw_keyval(uint32_t character) { return wpe_unicode_to_keyval(character); }

static gboolean stop(gpointer data) {
    NWPage *page = data;
    page->context = NULL;
    if (page->view) {
        g_object_set_data(G_OBJECT(page->view), "nw-page", NULL);
        g_signal_handlers_disconnect_by_data(page->view, page);
        g_signal_handlers_disconnect_by_data(webkit_web_view_get_user_content_manager(page->view), page);
        if (!page->related) webkit_web_view_terminate_web_process(page->view);
        g_object_unref(page->view);
        page->view = NULL;
    }
    return G_SOURCE_REMOVE;
}

// The page's few bytes stay: calls still queued for WebKit's thread find it closed.
void nw_page_stop(NWPage *page) { on_thread_sync(stop, page); }

// MARK: Pictures

typedef struct {
    uint8_t *bytes;
    size_t length, capacity;
} Buffer;

static void write_png(png_structp png, png_bytep data, png_size_t length) {
    Buffer *buffer = png_get_io_ptr(png);
    if (buffer->length + length > buffer->capacity) {
        buffer->capacity = (buffer->length + length) * 2;
        buffer->bytes = g_realloc(buffer->bytes, buffer->capacity);
    }
    memcpy(buffer->bytes + buffer->length, data, length);
    buffer->length += length;
}

static void flush_png(png_structp png) {}

// WebKit's pictures are premultiplied BGRA in the machine's order, little-endian on the machines servers run; a PNG is
// straight RGBA.
bool nw_png(const uint8_t *bytes, int32_t width, int32_t height, int32_t stride, uint8_t **out, size_t *length) {
    if (width <= 0 || height <= 0 || stride < width * 4) return false;
    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    png_infop info = png ? png_create_info_struct(png) : NULL;
    Buffer buffer = {0};
    uint8_t *row = g_malloc((size_t)width * 4);
    if (!info || setjmp(png_jmpbuf(png))) {
        png_destroy_write_struct(&png, info ? &info : NULL);
        g_free(buffer.bytes);
        g_free(row);
        return false;
    }
    png_set_write_fn(png, &buffer, write_png, flush_png);
    png_set_IHDR(png, info, (png_uint_32)width, (png_uint_32)height, 8, PNG_COLOR_TYPE_RGBA, PNG_INTERLACE_NONE,
                 PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    png_write_info(png, info);
    for (int32_t y = 0; y < height; y++) {
        const uint8_t *source = bytes + (size_t)y * (size_t)stride;
        for (int32_t x = 0; x < width; x++) {
            uint8_t b = source[x * 4], g = source[x * 4 + 1], r = source[x * 4 + 2], a = source[x * 4 + 3];
            uint8_t *pixel = row + x * 4;
            if (a == 0) pixel[0] = pixel[1] = pixel[2] = 0;
            else {
                pixel[0] = (uint8_t)((r * 255 + a / 2) / a);
                pixel[1] = (uint8_t)((g * 255 + a / 2) / a);
                pixel[2] = (uint8_t)((b * 255 + a / 2) / a);
            }
            pixel[3] = a;
        }
        png_write_row(png, row);
    }
    png_write_end(png, NULL);
    png_destroy_write_struct(&png, &info);
    g_free(row);
    *out = buffer.bytes;
    *length = buffer.length;
    return true;
}

void nw_free(void *pointer) { g_free(pointer); }
