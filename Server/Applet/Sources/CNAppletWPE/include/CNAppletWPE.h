// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef CNAPPLETWPE_H
#define CNAPPLETWPE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// A noodlet's page in WPE WebKit, which runs on a thread of its own with GLib's main loop. Every function here may be
// called from any thread: each hands its work to WebKit's thread. Callbacks come on WebKit's thread.

typedef struct NAPage NAPage;

typedef struct {
    // A message the page sent through `noodle`, as JSON, from the page at `uri`; answer it once with na_reply.
    void (*message)(void *context, void *reply, const char *json, const char *uri);
    // A request for one of the package's files; answer it once with na_scheme_reply.
    void (*scheme)(void *context, void *request, const char *uri, const char *method, const char *range);
    // Whether a navigation to `uri` may go ahead, asked of a page whose main frame is at `current`.
    bool (*navigate)(void *context, const char *uri, bool link, const char *current);
    // Whether a response may be shown, as the type it is (`can_show`) and its Content-Disposition say.
    bool (*respond)(void *context, const char *uri, bool can_show, const char *disposition);
    // The main frame now shows `uri`.
    void (*committed)(void *context, const char *uri);
    // The page loaded, or failed to with `error`.
    void (*loaded)(void *context, const char *error);
    // The page's web process ended, saying why.
    void (*ended)(void *context, const char *reason);
} NACallbacks;

typedef struct {
    const char *data_directory;
    const char *cache_directory;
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
} NAPageSetup;

typedef void (*NAResult)(void *call, const char *json, const char *error);
typedef void (*NAPicture)(void *call, int32_t width, int32_t height, int32_t stride, const uint8_t *bytes, size_t length,
                          const char *error);

// Registers the package's scheme and starts WebKit's thread, once.
void na_start(const char *scheme);
// A page, not yet loaded, or NULL with `error` set, to free.
NAPage *na_page_new(const NAPageSetup *setup, const NACallbacks *callbacks, void *context, char **error);
void na_page_load(NAPage *page, const char *uri);
void na_page_evaluate(NAPage *page, const char *body, void *call, NAResult done);
void na_page_picture(NAPage *page, void *call, NAPicture done);
void na_page_set_muted(NAPage *page, bool muted);
// kind: 0 move, 1 press, 2 release; button 1 the main one, 3 the secondary. `count` is a press's clicks so far.
void na_page_pointer(NAPage *page, int32_t kind, uint32_t button, double x, double y, uint32_t count);
void na_page_scroll(NAPage *page, double x, double y, double dx, double dy);
// Ends the page. Once it returns, no callback comes for it again.
void na_page_stop(NAPage *page);

void na_reply(void *reply, const char *json, const char *error);
void na_scheme_reply(void *request, int32_t status, const char *const *names, const char *const *values, size_t count,
                     const uint8_t *body, size_t length);
void na_free(void *pointer);

#endif
