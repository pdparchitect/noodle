// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "Proxy.h"
#include <gio/gio.h>
#include <string.h>

// SOCKS5 with mandatory username/password authentication, TCP CONNECT only. WebKit keeps the
// original name for HTTP and TLS. Redirects to another endpoint need their own checked connection.
static char *password;
static NWPublicAddress allowed;
static GMutex limits_lock;
static GHashTable *pending;
enum { workers = 64, per_session = 24, deadline_ms = 10000 };

// Reserve only during lookup and connection. Long-lived streams occupy no worker.
static gboolean reserve(const char *id, int change) {
    g_mutex_lock(&limits_lock);
    int count = GPOINTER_TO_INT(g_hash_table_lookup(pending, id)) + change;
    if (!count) g_hash_table_remove(pending, id);
    else if (count <= per_session) g_hash_table_replace(pending, g_strdup(id), GINT_TO_POINTER(count));
    g_mutex_unlock(&limits_lock);
    return count <= per_session;
}

typedef struct {
    GInputStream *in;
    GOutputStream *out;
    GCancellable *cancel;
} Request;

static gboolean receive(Request *request, void *buffer, gsize size) {
    gsize count;
    return g_input_stream_read_all(request->in, buffer, size, &count, request->cancel, NULL) && count == size;
}

static gboolean send_bytes(Request *request, const guint8 *bytes, gsize size) {
    return g_output_stream_write_all(request->out, bytes, size, NULL, request->cancel, NULL);
}

// RFC 1929 length-prefixed strings, also used by RFC 1928 for host names.
static gboolean read_name(Request *request, char name[256]) {
    guint8 size;
    if (!receive(request, &size, 1) || !size || !receive(request, name, size) || memchr(name, 0, size)) return FALSE;
    name[size] = 0;
    return TRUE;
}

static gboolean authenticate(Request *request, char id[256]) {
    guint8 hello[2], methods[255], version;
    char token[256];
    if (!receive(request, hello, 2) || hello[0] != 5 || !receive(request, methods, hello[1]) || !memchr(methods, 2, hello[1]))
        return FALSE;
    if (!send_bytes(request, (guint8[]){5, 2}, 2) || !receive(request, &version, 1) || version != 1 ||
        !read_name(request, id) || !g_uuid_string_is_valid(id) || !read_name(request, token) || strcmp(token, password))
        return FALSE;
    return send_bytes(request, (guint8[]){1, 0}, 2);
}

// Check the complete answer before trying even the first address. Connect with the same numeric
// objects, with no second name lookup and no proxy inherited from the service environment.
static GSocketConnection *connect_checked(const char *host, guint16 port, GCancellable *cancel) {
    if (!port || g_cancellable_is_cancelled(cancel)) return NULL;
    g_autoptr(GResolver) resolver = g_resolver_get_default();
    g_autolist(GInetAddress) addresses = g_resolver_lookup_by_name(resolver, host, cancel, NULL);
    for (GList *entry = addresses; entry; entry = entry->next) {
        g_autofree char *text = g_inet_address_to_string(entry->data);
        if (g_cancellable_is_cancelled(cancel) || !allowed(text)) return NULL;
    }
    for (GList *entry = addresses; entry; entry = entry->next) {
        if (g_cancellable_is_cancelled(cancel)) return NULL;
        g_autoptr(GSocketAddress) address = g_inet_socket_address_new(entry->data, port);
        g_autoptr(GSocket) socket = g_socket_new(g_socket_address_get_family(address), G_SOCKET_TYPE_STREAM,
                                                G_SOCKET_PROTOCOL_TCP, NULL);
        if (!socket) continue;
        // Leave time for another address when the first route is unavailable.
        if (entry->next) g_socket_set_timeout(socket, 2);
        if (g_socket_connect(socket, address, cancel, NULL)) {
            g_socket_set_timeout(socket, 0);
            return g_socket_connection_factory_create_connection(socket);
        }
    }
    return NULL;
}

static GSocketConnection *handshake(Request *request) {
    guint8 header[4], bytes[16];
    char host[256], id[256];
    if (!authenticate(request, id) || !receive(request, header, 4) || header[0] != 5 || header[1] != 1 || header[2]) return NULL;
    if (header[3] == 3) {
        if (!read_name(request, host)) return NULL;
    } else {
        if (header[3] != 1 && header[3] != 4) return NULL;
        if (!receive(request, bytes, header[3] == 1 ? 4 : 16)) return NULL;
        GSocketFamily family = header[3] == 1 ? G_SOCKET_FAMILY_IPV4 : G_SOCKET_FAMILY_IPV6;
        g_autoptr(GInetAddress) address = g_inet_address_new_from_bytes(bytes, family);
        g_autofree char *text = g_inet_address_to_string(address);
        g_strlcpy(host, text, sizeof host);
    }
    guint16 port;
    if (!receive(request, &port, 2)) return NULL;
    g_autoptr(GSocketConnection) upstream = NULL;
    if (reserve(id, 1)) {
        upstream = connect_checked(host, GUINT16_FROM_BE(port), request->cancel);
        reserve(id, -1);
    }
    guint8 response[10] = {5, upstream ? 0 : 2, 0, 1};
    if (!send_bytes(request, response, sizeof response)) return NULL;
    return g_steal_pointer(&upstream);
}

static gboolean expire(gpointer data) {
    g_cancellable_cancel(data);
    return G_SOURCE_REMOVE;
}

static GSource *cancel_after(GCancellable *cancel, guint duration_ms) {
    GSource *timer = g_timeout_source_new(duration_ms);
    g_source_set_callback(timer, expire, g_object_ref(cancel), g_object_unref);
    g_source_attach(timer, NULL);
    return timer;
}

// One timer for the entire handshake, including DNS and all retries. Once connected, GIO
// relays the data asynchronously and closes both streams when either side finishes.
static gboolean serve_proxy(GThreadedSocketService *service, GSocketConnection *client, GObject *source, gpointer data) {
    GSocket *socket = g_socket_connection_get_socket(client);
    g_socket_set_timeout(socket, 5);
    g_autoptr(GCancellable) cancel = g_cancellable_new();
    g_autoptr(GSource) timer = cancel_after(cancel, deadline_ms);
    Request request = {g_io_stream_get_input_stream(G_IO_STREAM(client)), g_io_stream_get_output_stream(G_IO_STREAM(client)), cancel};
    g_autoptr(GSocketConnection) upstream = handshake(&request);
    g_source_destroy(timer);
    if (!upstream || g_cancellable_is_cancelled(cancel)) return TRUE;
    g_socket_set_timeout(socket, 0);
    g_io_stream_splice_async(G_IO_STREAM(client), G_IO_STREAM(upstream),
                             G_IO_STREAM_SPLICE_CLOSE_STREAM1 | G_IO_STREAM_SPLICE_CLOSE_STREAM2,
                             G_PRIORITY_DEFAULT, NULL, NULL, NULL);
    return TRUE;
}

// Started once on WebKit's thread. The endpoint and password last for the life of the service.
char *nw_proxy_start(const char *token, NWPublicAddress check) {
    if (!token || !*token || !check) return NULL;
    g_autoptr(GInetAddress) loopback = g_inet_address_new_loopback(G_SOCKET_FAMILY_IPV4);
    g_autoptr(GSocketAddress) bind = g_inet_socket_address_new(loopback, 0);
    g_autoptr(GSocketAddress) actual = NULL;
    GSocketService *service = g_threaded_socket_service_new(workers);
    if (!g_socket_listener_add_address(G_SOCKET_LISTENER(service), bind, G_SOCKET_TYPE_STREAM,
                                       G_SOCKET_PROTOCOL_TCP, NULL, &actual, NULL)) {
        g_object_unref(service);
        return NULL;
    }
    password = g_strdup(token);
    allowed = check;
    pending = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    g_signal_connect(service, "run", G_CALLBACK(serve_proxy), NULL);
    return g_strdup_printf("%s@127.0.0.1:%u", password, g_inet_socket_address_get_port(G_INET_SOCKET_ADDRESS(actual)));
}
