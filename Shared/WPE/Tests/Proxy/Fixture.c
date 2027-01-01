// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Standalone so the certificate, listener control and synthetic DNS stay out of the service API.
// Run with fixture.py. Use only loopback addresses, including for the mixed-answer test.
#include "../../Sources/CNoodleWPE/CNoodleWPE.c"
#include <string.h>

static GSocketService *listener;
static int lookups, checks, attempts, tunnels;
static gboolean mixed, retry, unavailable;

static GSocketService *capture_listener(int threads) {
    listener = g_threaded_socket_service_new(threads);
    return listener;
}

static GList *resolve(GResolver *resolver, const char *name, GCancellable *cancel, GError **error) {
    if (!strcmp(name, "slow.invalid")) {
        GPollFD fd;
        g_assert_true(g_cancellable_make_pollfd(cancel, &fd));
        g_assert_cmpint(g_poll(&fd, 1, 2000), ==, 1);
        g_cancellable_release_fd(cancel);
        return NULL;
    }
    if (mixed || retry) {
        g_assert_cmpstr(name, ==, "fixture.invalid");
        lookups++;
        GList *addresses = g_list_append(NULL, g_inet_address_new_from_string("127.0.0.1"));
        return g_list_append(addresses, g_inet_address_new_from_string(mixed ? "::1" : "127.0.0.1"));
    }
    if (strcmp(name, "localhost") && strcmp(name, "127.0.0.1")) return NULL;
    return g_list_append(NULL, g_inet_address_new_from_string("127.0.0.1"));
}

static gboolean connect_socket(GSocket *socket, GSocketAddress *address, GCancellable *cancel, GError **error) {
    if (mixed || retry) {
        g_assert_cmpuint(g_socket_get_timeout(socket), ==, attempts == 0 ? 2 : 0);
        attempts++;
        return FALSE;
    }
    if (!g_socket_connect(socket, address, cancel, error)) return FALSE;
    g_atomic_int_inc(&tunnels);
    return TRUE;
}

#define g_socket_listener_add_address(...) (!unavailable && g_socket_listener_add_address(__VA_ARGS__))
#define g_threaded_socket_service_new capture_listener
#define g_resolver_lookup_by_name resolve
#define g_socket_connect connect_socket
#include "../../Sources/CNoodleWPE/Proxy.c"
#undef g_socket_connect
#undef g_resolver_lookup_by_name
#undef g_threaded_socket_service_new
#undef g_socket_listener_add_address

static bool fixture_address(const char *address) {
    if (mixed) checks++;
    return !strcmp(address, "127.0.0.1");
}

static gboolean trust_fixture(gpointer data) {
    NWSession *session = data;
    g_autoptr(GTlsCertificate) certificate = g_tls_certificate_new_from_file("fixture.crt", NULL);
    g_assert_nonnull(certificate);
    webkit_network_session_allow_tls_certificate_for_host(session->session, certificate, "localhost");
    return G_SOURCE_REMOVE;
}

static gboolean stop_listener(gpointer unused) {
    g_socket_service_stop(listener);
    g_socket_listener_close(G_SOCKET_LISTENER(listener));
    return G_SOURCE_REMOVE;
}

static GAsyncQueue *events, *files;
static char *destination;

static bool navigate(void *context, const char *url, bool link, const char *current) {
    return g_str_has_prefix(url, "https://localhost:");
}

static int32_t respond(void *context, const char *url, bool show, const char *disposition,
                       bool main_frame, int32_t status, const char *headers) {
    g_assert_cmpint(status, ==, 200);
    return g_str_has_prefix(disposition, "attachment") ? 2 : 1;
}

static void committed(void *context, const char *url) {}

static void loaded(void *context, const char *error, bool interrupted) {
    if (!interrupted) g_async_queue_push(events, g_strdup(error ? "failed" : "loaded"));
}

static void ended(void *context, const char *reason) {
    g_error("WebKit ended: %s", reason);
}

static void fixture_evaluated(void *context, const char *json, const char *error) {
    if (error) g_error("Script failed: %s", error);
    g_async_queue_push(events, g_strdup(json ? json : "null"));
}

static void download(void *context, void *handle, void *page, const char *uri, const char *name, const char *path) {
    destination = g_strdup(path);
}

static void finished(void *context, void *handle, const char *error) {
    if (error) g_error("Download failed: %s", error);
    char *contents = NULL;
    g_assert_true(g_file_get_contents(destination, &contents, NULL, NULL));
    g_free(destination);
    g_async_queue_push(files, contents);
}

static void expect(GAsyncQueue *queue, const char *step, const char *expected) {
    g_autofree char *received = g_async_queue_timeout_pop(queue, 15 * G_TIME_SPAN_SECOND);
    g_assert_cmpstr(received, ==, expected);
    g_print("%s passed\n", step);
}

static void check_limits(void) {
    for (int i = 0; i < per_session; ++i) g_assert_true(reserve("first", 1));
    g_assert_false(reserve("first", 1));
    g_assert_true(reserve("second", 1));
    reserve("second", -1);
    for (int i = 0; i < per_session; ++i) reserve("first", -1);
    g_assert_cmpuint(g_hash_table_size(pending), ==, 0);

    g_autoptr(GCancellable) cancel = g_cancellable_new();
    g_autoptr(GSource) timer = cancel_after(cancel, 100);
    g_assert_null(connect_checked("slow.invalid", 443, cancel));
    g_assert_true(g_cancellable_is_cancelled(cancel));
    g_source_destroy(timer);
    g_print("Separate session limits and lookup deadline passed\n");
}

// Simulate an unavailable listener in a fresh process. Both hosts should report the same reason.
static void check_listener_failure(void) {
    unavailable = TRUE;
    g_autofree char *token = g_uuid_string_random();
    nw_start(NULL, token, fixture_address);
    NWSessionCallbacks downloads = {0};
    g_assert_null(nw_session_new("data", "cache", "incoming", 0, false, &downloads, NULL));
    g_assert_nonnull(nw_proxy_error());
    g_assert_nonnull(strstr(nw_proxy_error(), "web proxy could not start"));
    NWPageSetup setup = {.data_directory = "data", .cache_directory = "cache"};
    NWCallbacks callbacks = {0};
    char *error = NULL;
    g_assert_null(nw_page_new(&setup, &callbacks, NULL, &error));
    g_assert_cmpstr(error, ==, nw_proxy_error());
    g_print("Unavailable listener: %s\n", error);
    nw_free(error);
}

// Exercise the same launch queue as the service, without waiting for a clock or starting WebKit.
static void check_launch_expiry(void) {
    GQueue launches = G_QUEUE_INIT;
    const gint64 second = G_TIME_SPAN_SECOND;
    record_launch(&launches, 1, 0);
    g_assert_true(pending_launch(&launches, 0, 1, 5 * second));
    record_launch(&launches, 2, 20 * second);
    g_assert_true(pending_launch(&launches, 0, 1, 30 * second));
    // Retrying the earlier deletion can now finish. A newer launch still needs its own reply.
    g_assert_false(pending_launch(&launches, 0, 1, 30 * second + 1));
    acknowledge_launch(&launches, 1);
    g_assert_true(pending_launch(&launches, 0, 2, 31 * second));
    g_assert_false(pending_launch(&launches, 2, 2, 31 * second));
    acknowledge_launch(&launches, 2);
    g_assert_false(pending_launch(&launches, 0, 2, 31 * second));
    g_assert_true(g_queue_is_empty(&launches));
}

int main(int argc, char **argv) {
    check_launch_expiry();
    g_assert_cmpint(argc, ==, 2);
    if (!strcmp(argv[1], "--no-listener")) {
        check_listener_failure();
        return 0;
    }
    events = g_async_queue_new();
    files = g_async_queue_new();
    g_autofree char *token = g_uuid_string_random();
    nw_start(NULL, token, fixture_address);
    g_assert_nonnull(listener);
    check_limits();
    g_autoptr(GCancellable) cancel = g_cancellable_new();
    mixed = TRUE;
    g_assert_null(connect_checked("fixture.invalid", 443, cancel));
    g_assert_cmpint(lookups, ==, 1);
    g_assert_cmpint(checks, ==, 2);
    g_assert_cmpint(attempts, ==, 0);
    mixed = FALSE;
    retry = TRUE;
    g_assert_null(connect_checked("fixture.invalid", 443, cancel));
    g_assert_cmpint(attempts, ==, 2);
    retry = FALSE;
    g_print("Mixed IPv4 and IPv6 answer rejected before connecting\n");

    NWSessionCallbacks downloads = {.download = download, .download_finished = finished};
    NWCallbacks callbacks = {.navigate = navigate, .respond = respond, .committed = committed, .loaded = loaded, .ended = ended};
    g_autofree char *data = g_canonicalize_filename("data", NULL);
    g_autofree char *cache = g_canonicalize_filename("cache", NULL);
    g_autofree char *incoming = g_canonicalize_filename("incoming", NULL);
    NWSession *session = nw_session_new(data, cache, incoming, 65536, false, &downloads, events);
    g_assert_nonnull(session);
    on_thread_sync(trust_fixture, session);
    NWPageSetup setup = {.session = session, .width = 640, .height = 480, .muted = true};
    char *error = NULL;
    NWPage *page = nw_page_new(&setup, &callbacks, events, &error);
    if (!page) g_error("Page creation failed: %s", error);

    g_autofree char *url = g_strdup_printf("https://localhost:%s/page", argv[1]);
    nw_page_load(page, url);
    expect(events, "HTTPS", "loaded");
    nw_page_evaluate(page, "return document.title", NULL, NULL, fixture_evaluated);
    expect(events, "Title", "\"Secure fixture\"");
    nw_page_evaluate(page, "return typeof RTCPeerConnection", NULL, NULL, fixture_evaluated);
    expect(events, "WebRTC disabled", "\"undefined\"");
    nw_page_evaluate(page, "return await new Promise(resolve => {"
                           "  const ws = new WebSocket('wss://' + location.host + '/socket');"
                           "  ws.onmessage = event => resolve(event.data);"
                           "  ws.onerror = () => resolve('error');"
                           "})", NULL, NULL, fixture_evaluated);
    expect(events, "Secure WebSocket", "\"hello\"");
    nw_page_evaluate(page, "await navigator.serviceWorker.register('/worker.js');"
                           "const worker = (await navigator.serviceWorker.ready).active;"
                           "if (worker.state === 'activating') await new Promise(resolve =>"
                           "  worker.addEventListener('statechange', resolve, { once: true }));"
                           "return worker.state", NULL, NULL, fixture_evaluated);
    expect(events, "Service worker installation and fetch", "\"activated\"");
    g_autofree char *notes = g_strdup_printf("https://localhost:%s/notes", argv[1]);
    nw_page_load(page, notes);
    expect(files, "Download", "via proxy");

    // The fixture closes every HTTP response, so each operation needs its own tunnel.
    g_assert_cmpint(g_atomic_int_get(&tunnels), >=, 5);

    // Use a fresh page and session. A cached response or a live tunnel would not test a new connection.
    nw_page_stop(page);
    nw_session_free(session);
    on_thread_sync(stop_listener, NULL);
    g_autofree char *fresh = g_canonicalize_filename("fresh", NULL);
    g_autofree char *fresh_cache = g_canonicalize_filename("fresh-cache", NULL);
    setup.session = nw_session_new(fresh, fresh_cache, incoming, 65536, false, &downloads, files);
    g_assert_nonnull(setup.session);
    on_thread_sync(trust_fixture, setup.session);
    GAsyncQueue *old = events;
    events = g_async_queue_new();
    g_async_queue_unref(old);
    page = nw_page_new(&setup, &callbacks, events, &error);
    if (!page) g_error("Page creation failed: %s", error);
    g_autofree char *after = g_strdup_printf("https://localhost:%s/after-stop", argv[1]);
    nw_page_load(page, after);
    expect(events, "Closed proxy listener", "failed");
    nw_page_stop(page);
    nw_session_free(setup.session);
    return 0;
}
