// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef CNOODLEWPE_H
#define CNOODLEWPE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Pages in WPE WebKit, which runs on a thread of its own with GLib's main loop: a noodlet's in nappletd, a browser's
// tab in nbrowserd. Every function here may be called from any thread: each hands its work to WebKit's thread.
// Page and session callbacks come on WebKit's thread. A callback left NULL is something the page doesn't do.

typedef struct NWPage NWPage;
typedef struct NWSession NWSession;

typedef struct {
    // A message the page sent through `noodle`, as JSON, from the page at `uri`; answer it once with nw_reply.
    void (*message)(void *context, void *reply, const char *json, const char *uri);
    // A request for the scheme nw_start registered; answer it once with nw_scheme_reply.
    void (*scheme)(void *context, void *request, const char *uri, const char *method, const char *range);
    // Whether a navigation to `uri` may go ahead, asked of a page whose main frame is at `current`.
    bool (*navigate)(void *context, const char *uri, bool link, const char *current);
    // What becomes of a response: 0 nothing, 1 shown, 2 downloaded. `can_show` says whether its type can be shown, and
    // `headers` are its headers, one "Name: value" a line.
    int32_t (*respond)(void *context, const char *uri, bool can_show, const char *disposition, bool main_frame,
                       int32_t status, const char *headers);
    // The main frame now shows `uri`.
    void (*committed)(void *context, const char *uri);
    // The page loaded, or failed to with `error`; `interrupted` when it stopped for another load or a download.
    void (*loaded)(void *context, const char *error, bool interrupted);
    // The page's web process ended, saying why.
    void (*ended)(void *context, const char *reason);

    // A new document starts loading.
    void (*started)(void *context);
    // The address, title or loading state changed.
    void (*changed)(void *context, const char *uri, const char *title, bool loading);
    // A dialog the page waits on: kind 0 alert, 1 confirm, 2 prompt, 3 leaving the page. Answer it once with
    // nw_dialog_answer. Without this callback every dialog is dismissed at once.
    void (*dialog)(void *context, void *dialog, int32_t kind, const char *message, const char *default_text);
    // Return the context for a related browser page. The host adopts the page or stops it.
    void *(*popup)(void *context, NWPage *related);
    // The page wants files for a file input; answer it once with nw_choose_files.
    void (*choose)(void *context, void *request, bool multiple);
    // The page closed itself.
    void (*closed)(void *context);
    // A subframe document appeared, or went away when uri is NULL.
    void (*frame)(void *context, const char *name, const char *uri);
} NWCallbacks;

typedef struct {
    const char *data_directory;
    const char *cache_directory;
    // The cookies, storage and downloads it shares with other pages, or NULL for its own in the directories above.
    NWSession *session;
    int32_t width;
    int32_t height;
    // Run at the start of every document of the main frame, in order.
    const char *const *scripts;
    size_t script_count;
    // Run at the start of every document of every frame.
    const char *const *frame_scripts;
    size_t frame_script_count;
    // Content rules, as WebKit's content blockers take them, or NULL; compiled into `filter_store`.
    const char *content_rules;
    const char *filter_store;
    bool muted;
    // Whether its scripts may open windows without a click, which `popup` then hears of.
    bool popups;
    // Only for a page with its own session. Default to the public web.
    bool local_network;
} NWPageSetup;

typedef struct {
    // A download began in a page of the session, whose context is `page` (NULL when it is gone), into `path`.
    void (*download)(void *context, void *download, void *page, const char *uri, const char *suggested, const char *path);
    // It ended, with `error` unless it finished.
    void (*download_finished)(void *context, void *download, const char *error);
} NWSessionCallbacks;

typedef void (*NWResult)(void *call, const char *json, const char *error);
typedef void (*NWPicture)(void *call, int32_t width, int32_t height, int32_t stride, const uint8_t *bytes, size_t length,
                          const char *error);
typedef void (*NWDone)(void *call, const char *error);

// Runs on a proxy worker for each numeric address before connecting.
typedef bool (*NWPublicAddress)(const char *address);
// Starts WebKit once, registering the pages' scheme and the service's random proxy password.
void nw_start(const char *scheme, const char *token, NWPublicAddress check);

// Why the proxy could not start, or NULL when available. Owned by the service.
const char *nw_proxy_error(void);

// Cookies, storage and caches in `data_directory` and `cache_directory`, for pages that share them; downloads land in
// `download_directory` until the host moves them, and stop once past `largest_download` bytes, unless it is 0.
// Unless local_network is set, every connection must use the service's own proxy.
NWSession *nw_session_new(const char *data_directory, const char *cache_directory, const char *download_directory,
                          uint64_t largest_download, bool local_network, const NWSessionCallbacks *callbacks, void *context);
// Deletes everything the session keeps, once none of its pages is left.
void nw_session_clear(NWSession *session, void *call, NWDone done);
// Lets go of it; pages still using it keep it until they stop.
void nw_session_free(NWSession *session);
void nw_download_cancel(void *download);

// A page, not yet loaded, or NULL with `error` set, to free.
NWPage *nw_page_new(const NWPageSetup *setup, const NWCallbacks *callbacks, void *context, char **error);
void nw_page_load(NWPage *page, const char *uri);
// 0 back, 1 forward, 2 reload, 3 stop loading.
void nw_page_go(NWPage *page, int32_t action);
// Runs `body` as an async function's in the page, in the world named `world` or the page's own when NULL.
void nw_page_evaluate(NWPage *page, const char *body, const char *world, void *call, NWResult done);
// Browser's web process extension, installed once before making any views.
void nw_frame_extension(const char *directory);
// Browser only. Wait outside the WebKit thread for the launches in (after, through] to initialize.
uint64_t nw_launch_sequence(void);
bool nw_wait_for_launches(uint64_t after, uint64_t through);
void nw_page_evaluate_frame(NWPage *page, const char *frame, const char *body, const char *world, void *call, NWResult done);
void nw_page_picture(NWPage *page, void *call, NWPicture done);
void nw_page_set_muted(NWPage *page, bool muted);
// kind: 0 move, 1 press, 2 release; button 1 the main one, 3 the secondary. `count` is a press's clicks so far.
void nw_page_pointer(NWPage *page, int32_t kind, uint32_t button, double x, double y, uint32_t count);
void nw_page_scroll(NWPage *page, double x, double y, double dx, double dy);
// A key by its WPE key value, pressed or let go.
void nw_page_key(NWPage *page, uint32_t keyval, bool pressed);
// Ends the page. Once it returns, no callback comes for it again.
void nw_page_stop(NWPage *page);

void nw_reply(void *reply, const char *json, const char *error);
void nw_scheme_reply(void *request, int32_t status, const char *const *names, const char *const *values, size_t count,
                     const uint8_t *body, size_t length);
// `text` is a prompt's answer.
void nw_dialog_answer(void *dialog, bool accept, const char *text);
// The files at `paths`, or none, which cancels.
void nw_choose_files(void *request, const char *const *paths, size_t count);
// The key value of a character, for typing it.
uint32_t nw_keyval(uint32_t character);

// A picture of nw_page_picture's kind as a PNG, in `*png`, to free; false when it can't be made.
bool nw_png(const uint8_t *bytes, int32_t width, int32_t height, int32_t stride, uint8_t **png, size_t *length);
void nw_free(void *pointer);

#endif
